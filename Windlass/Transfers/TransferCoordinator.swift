//
//  TransferCoordinator.swift
//  Windlass
//

import AppKit
import Foundation
import Observation
import os

/// Orchestrates downloads, uploads, deletes, and copies/moves for the UI, with a small
/// concurrency limit. Main-actor isolated bookkeeping; the actual I/O runs on `S3Service`
/// actors. Progress crosses back via a `Sendable` `AsyncStream` continuation, so the off-main
/// callback never captures this main-actor object.
///
/// An operation that can't start — credentials that can't be read, a destination that can't
/// be scanned, a drop with nothing in it — leaves a failed row rather than silently vanishing.
@Observable
final class TransferCoordinator {
    private(set) var transfers: [TransferItem] = [] {
        didSet {
            if hasTransfers == transfers.isEmpty { hasTransfers = !transfers.isEmpty }
        }
    }

    /// Whether there are any rows to show. Stored, and set only when it flips, so a view that
    /// merely shows or hides the transfers button isn't re-rendered by every progress update to
    /// `transfers`.
    private(set) var hasTransfers = false

    /// Invoked on the main actor when an operation succeeds, with the locations it wrote into or
    /// removed from: an upload's or copy's destination, a delete's folder, a move's source and
    /// destination.
    @ObservationIgnored var onChange: (([S3Location]) -> Void)?

    /// The Replace/Skip/Cancel prompt to show, when an operation would overwrite existing
    /// objects. Answered through `resolveConflict(_:with:)`.
    var pendingConflict: ConflictRequest? { conflicts.current }

    private let s3: S3Service
    private let store: ConnectionStore
    /// The bounded work queue that runs transfers; the coordinator owns only the S3-specific
    /// resources (session handles, scoped file access) layered on top of it.
    private let queue = TransferQueue(maxConcurrent: 3)

    private typealias Operation = TransferQueue.Operation

    /// Re-runs a failed transfer from its original inputs, asking any question it has again in
    /// `window` — the browser window whose Retry was clicked.
    private typealias Retry = @MainActor (_ window: UUID) -> Void

    private struct ScopedAccess: Sendable {
        let url: URL
        let didStart: Bool
    }

    /// A dropped/picked top-level item, expanded to its uploadable files, plus the scoped
    /// file access held for it until its transfer finishes.
    private struct Unit {
        let access: ScopedAccess
        let item: UploadPlan.Item
    }

    /// An upload expanded + scanned for destination conflicts, awaiting the user's
    /// Replace/Skip/Cancel choice.
    private struct PreparedUpload {
        let units: [Unit]
        let conflicts: Set<String>
        /// The number of distinct keys the upload writes.
        let total: Int
        let ticket: SessionTicket
        let bucket: String
        let location: S3Location
    }

    /// A copy expanded + scanned for destination conflicts, awaiting the user's
    /// Replace/Skip/Cancel choice.
    private struct PreparedCopy {
        let pairs: [TransferEngine.CopyPair]
        let conflicts: Set<String>
        let source: SessionTicket
        let destination: SessionTicket
        let sourceLocation: S3Location
        let destBucket: String
        let destLocation: S3Location
        let move: Bool
        let displayName: String
        /// Re-runs the whole copy from its original inputs (re-scanning conflicts), so a
        /// failed copy can be retried from the transfers list.
        let retry: Retry
    }

    /// A same-bucket move/rename expanded + scanned for destination conflicts, awaiting the
    /// user's Replace/Skip/Cancel choice.
    private struct PreparedMove {
        let pairs: [TransferEngine.MovePair]
        let conflicts: Set<String>
        let ticket: SessionTicket
        let bucket: String
        /// Where the items are moving out of.
        let location: S3Location
        /// Where they land: the destination folder, or `location` itself for a rename.
        let destination: S3Location
        let isRename: Bool
        let displayName: String
        /// Re-runs the whole move/rename from its original inputs (re-scanning conflicts), so
        /// a failed move can be retried from the transfers list.
        let retry: Retry
    }

    /// A prepared-but-unresolved operation waiting on the user's Replace/Skip/Cancel
    /// choice, tagged by kind so `apply` can route it.
    private enum PreparedConflict {
        case upload(PreparedUpload)
        case copy(PreparedCopy)
        case move(PreparedMove)

        /// The destination keys that already exist.
        var conflicts: Set<String> {
            switch self {
            case .upload(let upload): upload.conflicts
            case .copy(let copy): copy.conflicts
            case .move(let move): move.conflicts
            }
        }

        /// The operation's total item count, shown in the prompt.
        var total: Int {
            switch self {
            case .upload(let upload): upload.total
            case .copy(let copy): copy.pairs.count
            case .move(let move): move.pairs.count
            }
        }
    }

    /// Session handles each in-flight transfer is holding open on `S3Service`, keyed by
    /// transfer id. Released when the transfer reaches a terminal state, so a connection
    /// stays open for exactly as long as a transfer is using it.
    @ObservationIgnored private var transferHandles: [UUID: [UUID]] = [:]
    /// Scoped file access each in-flight transfer holds, keyed by transfer id. Stopped when
    /// the transfer finishes.
    @ObservationIgnored private var transferAccess: [UUID: ScopedAccess] = [:]
    /// The prepare-then-enqueue tasks (conflict scans) in flight, keyed by their own id.
    /// Tracked so they can be cancelled and awaited at shutdown rather than being torn down
    /// mid-scan while holding a retained session.
    @ObservationIgnored private var preparations: [UUID: Task<Void, Never>] = [:]
    /// Retry thunks for retryable transfers, keyed by transfer id. A retry removes the failed
    /// row and re-runs the original request from its captured inputs. Populated for downloads,
    /// deletes, copies, and moves/renames — each self-contains its inputs and re-runs safely
    /// (a copy/move re-scans conflicts; a delete of a gone key is a no-op). Not populated for
    /// uploads: their security-scoped file access is released when the transfer finishes, and a
    /// per-file retry can't re-acquire it, while re-running the whole drop would duplicate the
    /// files that did upload. Cleared when the transfer succeeds or its row is cleared/cancelled.
    @ObservationIgnored private var retryActions: [UUID: Retry] = [:]
    /// Prepared operations awaiting the user's Replace/Skip/Cancel answer, prompted one at a
    /// time so overlapping prompts queue instead of clobbering each other. Each is asked in the
    /// browser window its operation came from.
    private let conflicts = ConflictPrompts<PreparedConflict>()
    /// The browser windows open now, which are the only ones a prompt can be asked in.
    @ObservationIgnored private var openWindows: Set<UUID> = []
    private nonisolated static let logger = Logger(category: "transfers")

    /// The failure shown when an operation's connection has no readable credentials.
    private static let missingCredentials = "Couldn’t find the credentials for this connection."

    init(s3: S3Service, store: ConnectionStore) {
        self.s3 = s3
        self.store = store
        conflicts.onResolve = { [weak self] resolution, prepared in
            self?.apply(resolution, to: prepared)
        }
    }

    var activeCount: Int { transfers.lazy.filter { !$0.isFinished }.count }

    /// The session ticket for a connection (or one aggregate member), or `nil` when its
    /// credentials can't be read. Callers report that as a failed row.
    private func ticket(connectionID: UUID, memberID: UUID?) -> SessionTicket? {
        store.sessionTicket(connectionID: connectionID, memberID: memberID)
    }

    /// Records a failure that happened *before* any transfer could be created — an
    /// unreadable drop, a folder that held no files, credentials that can't be resolved, a
    /// destination that couldn't be scanned.
    ///
    /// Uses the same red row the list already shows for a failed transfer, because the
    /// alternative these replace is an action that produced no feedback whatsoever. No retry
    /// action is registered, so the row shows no trailing control.
    /// - Parameters:
    ///   - message: What went wrong, shown on the row.
    ///   - direction: The operation that was attempted.
    ///   - fileName: The row's title — the item the user acted on, where one is known.
    ///   - bucket: The destination bucket, when known.
    ///   - key: The destination prefix, when known.
    func reportFailure(_ message: String, direction: TransferDirection = .upload,
                       fileName: String, bucket: String = "", key: String = "") {
        Self.logger.error("\(String(describing: direction), privacy: .public) failed before it started: \(message, privacy: .public)")
        transfers.insert(
            TransferItem(id: UUID(), direction: direction, fileName: fileName,
                         bucket: bucket, key: key, state: .failed(message)),
            at: 0
        )
    }

    // MARK: Download

    /// Downloads an object, folder, or whole bucket into the Downloads folder, under a name that
    /// nothing there — and no download still in flight — already has. A folder or bucket lands
    /// as a folder of that name holding everything under it.
    func downloadToDownloads(_ item: S3Item, connectionID: UUID) {
        // A queued download has no file yet, so its name is reserved explicitly: two queued
        // downloads of same-named objects would otherwise pick the same path, and the second
        // would delete the first's file when it started writing.
        let pending = Set(transfers.lazy
            .filter { $0.direction == .download && !$0.isFinished }
            .compactMap(\.localURL))
        let destination = FileDestinations.unique(item.name, in: FileDestinations.downloads, reserved: pending,
                                                  isDirectory: item.isContainer)
        if item.isContainer {
            downloadTree(item, to: destination, connectionID: connectionID)
        } else {
            download(item, to: destination, connectionID: connectionID)
        }
    }

    private func download(_ item: S3Item, to destinationURL: URL, connectionID: UUID) {
        guard item.kind == .object, let bucket = item.bucket else { return }
        guard let ticket = ticket(connectionID: connectionID, memberID: item.memberID) else {
            reportFailure(Self.missingCredentials, direction: .download, fileName: item.name,
                          bucket: bucket, key: item.key)
            return
        }
        let row = TransferItem(id: UUID(), direction: .download, fileName: item.name,
                               bucket: bucket, key: item.key, localURL: destinationURL, state: .queued)
        let s3 = self.s3
        let key = item.key
        let cid = ticket.connection.id
        // Downloads re-run from just these inputs, so they can be retried on failure — under a
        // freshly chosen name, since something may have been saved at the old one meanwhile.
        start(row, retry: { [weak self] _ in self?.downloadToDownloads(item, connectionID: connectionID) },
              tickets: [ticket]) { progress in
            try await s3.download(connectionID: cid, bucket: bucket, key: key, to: destinationURL) { fraction in
                progress(TransferProgress(fraction: fraction, detail: nil))
            }
        }
    }

    /// Downloads everything under a folder or bucket into a new folder at `rootURL`, as one row.
    private func downloadTree(_ item: S3Item, to rootURL: URL, connectionID: UUID) {
        guard let (bucket, prefix) = Self.source(of: item) else { return }
        guard DownloadPlan.isPlaceable(item.name), !item.name.contains(S3Path.delimiter) else {
            reportFailure("Can’t download “\(item.name)” — its name can’t be used for a folder on this Mac.",
                          direction: .download, fileName: item.name, bucket: bucket, key: prefix)
            return
        }
        guard let ticket = ticket(connectionID: connectionID, memberID: item.memberID) else {
            reportFailure(Self.missingCredentials, direction: .download, fileName: item.name,
                          bucket: bucket, key: prefix)
            return
        }
        let row = TransferItem(id: UUID(), direction: .download, fileName: item.name,
                               bucket: bucket, key: prefix, localURL: rootURL, state: .queued)
        let s3 = self.s3
        let cid = ticket.connection.id
        // A failed download removes its folder, so a retry starts over — under a freshly chosen
        // name, like an object's.
        start(row, retry: { [weak self] _ in self?.downloadToDownloads(item, connectionID: connectionID) },
              tickets: [ticket]) { progress in
            try await TransferEngine.downloadTree(s3: s3, connectionID: cid, bucket: bucket, prefix: prefix,
                                                  to: rootURL, progress: progress)
        }
    }

    /// Where an item's objects live: an object or folder in its bucket under its key, and a
    /// bucket node — which carries its name rather than a `bucket` — across its whole keyspace.
    private static func source(of item: S3Item) -> (bucket: String, key: String)? {
        item.kind == .bucket ? (item.name, "") : item.bucket.map { ($0, item.key) }
    }

    // MARK: Export

    /// Downloads an object, folder, or bucket into a fresh scratch folder for another app to
    /// take — what dragging it into Finder does — as a row in the transfers list, so the drop
    /// shows its progress and can be cancelled. Finder shows neither for a promised file: it
    /// only sees the file once it's finished, and copies it to where it was dropped then.
    ///
    /// Starts at once rather than queueing behind other transfers, since the drop waits on it.
    /// Not retryable: by the time it fails, the drop it was for has failed too.
    /// - Parameters:
    ///   - item: What was dragged.
    ///   - connectionID: The connection it was dragged from.
    ///   - onProgress: Also receives the fraction done, for the drag's own `Progress`.
    /// - Returns: The downloaded file or folder, in a scratch folder reaped on the next launch.
    /// - Throws: `CancellationError` when cancelled — from the row, or by cancelling the task
    ///   awaiting this — otherwise why the export failed, which is also left on its row.
    func export(_ item: S3Item, connectionID: UUID,
                onProgress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard let (bucket, key) = Self.source(of: item) else {
            throw S3Error.invalidConfiguration("Can’t export “\(item.name)”.")
        }
        guard let ticket = ticket(connectionID: connectionID, memberID: item.memberID) else {
            reportFailure(Self.missingCredentials, direction: .download, fileName: item.name,
                          bucket: bucket, key: key)
            throw S3Error.invalidConfiguration(Self.missingCredentials)
        }
        let directory = try TempScratch.newDirectory()
        guard let destination = S3Path.fileURL(forKey: item.name, underPrefix: "", in: directory) else {
            try? FileManager.default.removeItem(at: directory)
            throw S3Error.invalidConfiguration("Can’t export “\(item.name)” — unsupported name.")
        }

        let row = TransferItem(id: UUID(), direction: .download, fileName: item.name,
                               bucket: bucket, key: key, state: .queued)
        let id = row.id
        let s3 = self.s3
        let cid = ticket.connection.id
        let isTree = item.isContainer
        let operation: Operation = { progress in
            let report: @Sendable (TransferProgress) -> Void = {
                progress($0)
                onProgress($0.fraction)
            }
            if isTree {
                try await TransferEngine.downloadTree(s3: s3, connectionID: cid, bucket: bucket, prefix: key,
                                                      to: destination, progress: report)
            } else {
                try await s3.download(connectionID: cid, bucket: bucket, key: key, to: destination) {
                    report(TransferProgress(fraction: $0, detail: nil))
                }
            }
        }
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    start(row, onOutcome: { outcome in
                        switch outcome {
                        case .completed: continuation.resume(returning: destination)
                        case .cancelled: continuation.resume(throwing: CancellationError())
                        case .failed(let message): continuation.resume(throwing: S3Error.underlying(message))
                        }
                    }, tickets: [ticket], immediate: true, operation: operation)
                }
            } onCancel: {
                Task { @MainActor [weak self] in self?.cancel(id) }
            }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    // MARK: Upload

    /// Uploads dropped/picked items to `location`, prompting first if any would overwrite
    /// existing objects. Folders are expanded off the main thread and each uploads as a
    /// single aggregate transfer.
    /// - Parameters:
    ///   - urls: The dropped or picked files and folders.
    ///   - location: The bucket and folder to upload into.
    ///   - window: The browser window the upload was started from, where any prompt is asked.
    func uploadItems(_ urls: [URL], to location: S3Location, window: UUID) {
        guard let bucket = location.bucket else {
            Self.logger.error("uploadItems: \(urls.count) url(s) with no destination bucket")
            return
        }
        let name = urls.count == 1 ? urls[0].lastPathComponent : Formatters.count(urls.count, "item")
        guard let ticket = ticket(connectionID: location.connectionID, memberID: location.memberID) else {
            reportFailure(Self.missingCredentials, fileName: name, bucket: bucket, key: location.prefix)
            return
        }
        scanForConflicts(.upload, name: name, bucket: bucket, key: location.prefix, window: window) { [weak self] in
            guard let self,
                  let prepared = try await prepareUpload(urls: urls, ticket: ticket, bucket: bucket, location: location)
            else { return nil }
            return .upload(prepared)
        }
    }

    /// Expands the dropped items and scans the destination for keys they would overwrite.
    /// - Returns: The prepared upload, or `nil` when the drop held nothing to upload — already
    ///   reported as a failed row naming the empty items.
    /// - Throws: `TransferError.destinationCollision` when two of the files would upload to one
    ///   key, or an error when the destination can't be scanned completely. Every scoped access
    ///   taken here is released first.
    private func prepareUpload(urls: [URL], ticket: SessionTicket, bucket: String,
                               location: S3Location) async throws -> PreparedUpload? {
        let prefix = location.prefix
        var expanded: [Unit] = []
        for topURL in urls {
            let access = ScopedAccess(url: topURL, didStart: topURL.startAccessingSecurityScopedResource())
            var isDirectory: ObjCBool = false
            if !FileManager.default.fileExists(atPath: topURL.path, isDirectory: &isDirectory) {
                // Almost always a sandbox extension that was never issued — i.e. a URL that
                // didn't come off the drag pasteboard.
                Self.logger.error("upload: dropped item is unreachable: \(topURL.lastPathComponent, privacy: .public)")
            }
            let isDir = isDirectory.boolValue
            // Off-main: expanding a large folder walks the whole tree.
            let item = await Task.detached(priority: .utility) {
                UploadPlan.expand(topURL: topURL, prefix: prefix, isDirectory: isDir)
            }.value
            expanded.append(Unit(access: access, item: item))
        }

        let plan = UploadPlan.plan(expanded.map(\.item))
        let units = expanded.filter { !$0.item.entries.isEmpty }
        for unit in expanded where unit.item.entries.isEmpty { release(unit.access) }
        guard !units.isEmpty else {
            reportFailure(UploadPlan.emptyDropMessage(skipped: plan.skipped),
                          fileName: plan.skipped.first?.lastPathComponent ?? "Upload",
                          bucket: bucket, key: prefix)
            return nil
        }
        if !plan.skipped.isEmpty {
            Self.logger.notice("upload: skipped \(plan.skipped.count) item(s) that held no files")
        }

        // Two dropped items that upload to one key — same-named files picked from different
        // folders — would race, and whichever landed last would silently replace the other.
        if let key = TransferEngine.firstDuplicate(in: units.lazy.flatMap(\.item.entries).map(\.key)) {
            units.forEach { release($0.access) }
            throw TransferError.destinationCollision(key: key)
        }
        let keys = Set(units.flatMap { $0.item.entries.map(\.key) })
        do {
            let existing = try await TransferEngine.existingKeys(s3: s3, ticket: ticket, bucket: bucket, prefix: prefix)
            return PreparedUpload(units: units, conflicts: keys.intersection(existing), total: keys.count,
                                  ticket: ticket, bucket: bucket, location: location)
        } catch {
            units.forEach { release($0.access) }
            if error is CancellationError { throw error }
            throw S3Error.underlying("Couldn’t check “\(bucket)” for existing objects — \(S3Error.message(for: error))")
        }
    }

    private func enqueueUpload(_ prepared: PreparedUpload, skip: Set<String>) {
        for unit in prepared.units {
            let entries = skip.isEmpty ? unit.item.entries : unit.item.entries.filter { !skip.contains($0.key) }
            guard !entries.isEmpty else {
                release(unit.access)
                continue
            }
            if unit.item.isFolder {
                enqueueFolder(topURL: unit.item.topURL, entries: entries, access: unit.access, of: prepared)
            } else {
                enqueueFile(entry: entries[0], access: unit.access, of: prepared)
            }
        }
    }

    private func enqueueFile(entry: UploadEntry, access: ScopedAccess, of upload: PreparedUpload) {
        let location = upload.location
        let row = TransferItem(id: UUID(), direction: .upload, fileName: entry.url.lastPathComponent,
                               bucket: upload.bucket, key: entry.key, localURL: entry.url, state: .queued)
        let s3 = self.s3
        let url = entry.url
        let key = entry.key
        let bucket = upload.bucket
        let cid = upload.ticket.connection.id
        let headers = ObjectHeaders(forFileNamed: url.lastPathComponent)
        start(row, onSuccess: { [weak self] in self?.onChange?([location]) }, access: access, tickets: [upload.ticket]) { progress in
            try await s3.upload(connectionID: cid, localURL: url, bucket: bucket, key: key, headers: headers) { fraction in
                progress(TransferProgress(fraction: fraction, detail: nil))
            }
        }
    }

    private func enqueueFolder(topURL: URL, entries: [UploadEntry], access: ScopedAccess, of upload: PreparedUpload) {
        let location = upload.location
        let row = TransferItem(id: UUID(), direction: .upload, fileName: topURL.lastPathComponent,
                               bucket: upload.bucket, key: location.prefix + topURL.lastPathComponent + "/",
                               localURL: topURL, state: .queued,
                               detail: Formatters.count(entries.count, "file"))
        let s3 = self.s3
        let bucket = upload.bucket
        let cid = upload.ticket.connection.id
        start(row, onSuccess: { [weak self] in self?.onChange?([location]) }, access: access, tickets: [upload.ticket]) { progress in
            try await TransferEngine.uploadEntries(s3: s3, connectionID: cid, bucket: bucket, entries: entries, progress: progress)
        }
    }

    // MARK: Copy or move to a chosen destination

    /// Copies or moves `items` from `source` into `destination` — what a drop or a destination
    /// picker does once the user has chosen where the items go.
    ///
    /// A move within one bucket goes through `moveItems`: server-side, and safe however sources
    /// and destinations overlap. Everything else — including whole buckets, which a move within
    /// one bucket skips — goes through `copyItems`.
    /// - Parameters:
    ///   - items: The selected objects, folders, and/or buckets.
    ///   - source: Where the items are listed.
    ///   - destination: The bucket and folder they go to; refused unless it can receive them
    ///     (see `S3Location.canReceive`).
    ///   - move: Whether to remove the items from `source` once they've arrived.
    ///   - window: The browser window the request came from, where any prompt is asked.
    func transfer(_ items: [S3Item], from source: S3Location, to destination: S3Location, move: Bool,
                  window: UUID) {
        guard destination.canReceive(items, from: source) else {
            Self.logger.error("transfer: refused a destination that can't receive these items")
            return
        }
        let sameBucket = source.connectionID == destination.connectionID && source.memberID == destination.memberID
            && source.bucket == destination.bucket
        if move, sameBucket, !items.contains(where: { $0.kind == .bucket }) {
            moveItems(items, from: source, toPrefix: destination.prefix, window: window)
        } else {
            copyItems(items, from: source, to: destination, move: move, window: window)
        }
    }

    // MARK: Copy / move between buckets or connections

    /// Copies (or moves) objects, folders, and whole buckets into `destination`, on the same
    /// or another connection. Within one session the server copies each object directly;
    /// otherwise — and for any object the server refuses — it is downloaded from the source
    /// and uploaded to the destination, which is what makes cross-provider and cross-account
    /// copies work. A folder lands under its own name; a bucket's *contents* land directly in
    /// the destination. For `move`, the sources are deleted once every copy has succeeded.
    /// - Parameters:
    ///   - items: The selected objects, folders, and/or buckets.
    ///   - source: Where the items live; its bucket is `nil` when they are buckets.
    ///   - destination: The bucket and folder to copy into.
    ///   - move: Whether to delete the sources afterward.
    ///   - window: The browser window the request came from, where any prompt is asked.
    private func copyItems(_ items: [S3Item], from source: S3Location, to destination: S3Location, move: Bool,
                           window: UUID) {
        guard let destBucket = destination.bucket else {
            Self.logger.error("copyItems: the destination names no bucket")
            return
        }
        let displayName = Formatters.itemsLabel(items)
        guard let sourceTicket = ticket(connectionID: source.connectionID, memberID: source.memberID),
              let destinationTicket = ticket(connectionID: destination.connectionID, memberID: destination.memberID)
        else {
            reportFailure(Self.missingCredentials, direction: .copy, fileName: displayName,
                          bucket: destBucket, key: destination.prefix)
            return
        }
        let s3 = self.s3
        // Retries re-run the whole operation from its original inputs, re-scanning conflicts.
        let retry: Retry = { [weak self] window in
            self?.copyItems(items, from: source, to: destination, move: move, window: window)
        }
        scanForConflicts(.copy, name: displayName, bucket: destBucket, key: destination.prefix, window: window) {
            let scan = try await TransferEngine.prepareCopy(
                s3: s3, items: items, sourceBucket: source.bucket, source: sourceTicket,
                destBucket: destBucket, destPrefix: destination.prefix, destination: destinationTicket)
            // Nothing expanded (e.g. only empty folders/buckets were selected): abandon the
            // checking row rather than run an empty copy.
            guard !scan.pairs.isEmpty else { return nil }
            return .copy(PreparedCopy(pairs: scan.pairs, conflicts: scan.conflicts,
                                      source: sourceTicket, destination: destinationTicket,
                                      sourceLocation: source, destBucket: destBucket,
                                      destLocation: destination, move: move,
                                      displayName: displayName, retry: retry))
        }
    }

    /// Enqueues the actual copy transfer for a prepared (expanded + scanned) copy, skipping
    /// any destination keys in `skip`. Retains the source + destination sessions for the
    /// transfer's lifetime.
    private func enqueueCopy(_ prepared: PreparedCopy, skip: Set<String>) {
        let pairs = skip.isEmpty ? prepared.pairs : prepared.pairs.filter { !skip.contains($0.destKey) }
        guard !pairs.isEmpty else { return }
        let row = TransferItem(id: UUID(), direction: .copy, fileName: prepared.displayName,
                               bucket: prepared.destBucket, key: prepared.destLocation.prefix, state: .queued)
        let s3 = self.s3
        let srcID = prepared.source.connection.id, dstID = prepared.destination.connection.id
        let destBucket = prepared.destBucket, move = prepared.move
        let changed = move ? [prepared.destLocation, prepared.sourceLocation] : [prepared.destLocation]
        let onSuccess: () -> Void = { [weak self] in self?.onChange?(changed) }
        // A failed copy re-runs the whole operation from its original inputs.
        start(row, onSuccess: onSuccess, retry: prepared.retry,
              tickets: [prepared.source, prepared.destination]) { progress in
            try await TransferEngine.copyPairs(pairs, s3: s3, srcConnectionID: srcID, dstConnectionID: dstID,
                                               destBucket: destBucket, move: move, progress: progress)
        }
    }

    // MARK: Move / rename within a bucket

    /// Moves objects/folders from `location` into `destPrefix` within the same bucket
    /// (server-side copy + delete), prompting first on any destination collisions. Folders
    /// move their whole subtree; the sources are deleted only after every copy has succeeded.
    /// `window` is the browser window the move came from, where any prompt is asked.
    func moveItems(_ items: [S3Item], from location: S3Location, toPrefix destPrefix: String, window: UUID) {
        let specs = items.map { item in
            TransferEngine.MoveSpec(item: item, destBase: item.kind == .folder ? destPrefix + item.name + "/" : destPrefix + item.name)
        }
        prepareAndPromptMove(specs: specs, scanPrefix: destPrefix, location: location, isRename: false,
                             displayName: Formatters.itemsLabel(items), window: window,
                             retry: { [weak self] window in
                                 self?.moveItems(items, from: location, toPrefix: destPrefix, window: window)
                             })
    }

    /// Renames an item within its folder (same machinery as a move). Folders rename their
    /// whole subtree. `window` is the browser window the rename came from, where any prompt is
    /// asked.
    func renameItem(_ item: S3Item, to newName: String, in location: S3Location, window: UUID) {
        guard item.kind != .bucket, !S3Path.isBlank(name: newName) else { return }
        // Joined the same way for objects and folders, so a stray leading or trailing slash in
        // the typed name can't turn an object into a folder marker or add an empty segment.
        let destBase = S3Path.join(prefix: location.prefix, name: newName.trimmed, isFolder: item.kind == .folder)
        prepareAndPromptMove(specs: [TransferEngine.MoveSpec(item: item, destBase: destBase)],
                             scanPrefix: location.prefix, location: location, isRename: true,
                             displayName: item.name, window: window,
                             retry: { [weak self] window in
                                 self?.renameItem(item, to: newName, in: location, window: window)
                             })
    }

    /// Shows a transient "checking" row while it expands the selection and scans the
    /// destination off-main, then either enqueues the move or prompts on collisions.
    private func prepareAndPromptMove(specs: [TransferEngine.MoveSpec], scanPrefix: String, location: S3Location,
                                      isRename: Bool, displayName: String, window: UUID,
                                      retry: @escaping Retry) {
        guard let bucket = location.bucket else { return }
        let direction: TransferDirection = isRename ? .rename : .move
        guard let ticket = ticket(connectionID: location.connectionID, memberID: location.memberID) else {
            reportFailure(Self.missingCredentials, direction: direction, fileName: displayName,
                          bucket: bucket, key: scanPrefix)
            return
        }
        let s3 = self.s3
        let destination = S3Location(connectionID: location.connectionID, bucket: bucket,
                                     prefix: scanPrefix, memberID: location.memberID)
        scanForConflicts(direction, name: displayName, bucket: bucket, key: scanPrefix, window: window) {
            let scan = try await TransferEngine.prepareMove(s3: s3, ticket: ticket, bucket: bucket,
                                                            specs: specs, scanPrefix: scanPrefix)
            guard !scan.pairs.isEmpty else { return nil }
            return .move(PreparedMove(pairs: scan.pairs, conflicts: scan.conflicts, ticket: ticket,
                                      bucket: bucket, location: location, destination: destination,
                                      isRename: isRename, displayName: displayName, retry: retry))
        }
    }

    /// Enqueues the actual move for a prepared (expanded + scanned) operation, skipping any
    /// destination keys in `skip`. Retains the connection's session for the move's lifetime.
    private func enqueueMove(_ prepared: PreparedMove, skip: Set<String>) {
        let pairs = skip.isEmpty ? prepared.pairs : prepared.pairs.filter { !skip.contains($0.destKey) }
        guard !pairs.isEmpty else { return }
        let row = TransferItem(id: UUID(), direction: prepared.isRename ? .rename : .move,
                               fileName: prepared.displayName, bucket: prepared.bucket,
                               key: prepared.location.prefix, state: .queued)
        let s3 = self.s3
        let cid = prepared.ticket.connection.id
        let bucket = prepared.bucket
        let changed = [prepared.location, prepared.destination]
        // A failed move/rename re-runs the whole operation from its original inputs.
        start(row, onSuccess: { [weak self] in self?.onChange?(changed) },
              retry: prepared.retry, tickets: [prepared.ticket]) { progress in
            try await TransferEngine.movePairs(pairs, s3: s3, connectionID: cid, bucket: bucket, progress: progress)
        }
    }

    // MARK: Delete

    /// Deletes objects/folders in `location` as a tracked transfer, reporting aggregate progress.
    func deleteItems(_ items: [S3Item], in location: S3Location) {
        guard !items.isEmpty, let bucket = location.bucket else { return }
        let name = Formatters.itemsLabel(items)
        let key = items.first?.key ?? location.prefix
        guard let ticket = ticket(connectionID: location.connectionID, memberID: location.memberID) else {
            reportFailure(Self.missingCredentials, direction: .delete, fileName: name, bucket: bucket, key: key)
            return
        }
        let row = TransferItem(id: UUID(), direction: .delete, fileName: name, bucket: bucket, key: key,
                               state: .queued)
        let s3 = self.s3
        let cid = ticket.connection.id
        // A failed delete re-runs from its original inputs (deleting a gone key is a no-op).
        start(row, onSuccess: { [weak self] in self?.onChange?([location]) },
              retry: { [weak self] _ in self?.deleteItems(items, in: location) },
              tickets: [ticket]) { progress in
            try await s3.delete(connectionID: cid, bucket: bucket, items: items) { deleted, total in
                if total == 0 {
                    progress(TransferProgress(fraction: 0, detail: "Preparing…"))
                } else {
                    progress(TransferProgress(fraction: Double(deleted) / Double(total),
                                              detail: Formatters.progress("Deleted", done: deleted, of: total)))
                }
            }
        }
    }

    // MARK: Conflicts

    /// Shows a transient "checking" row while `scan` expands the selection and scans the
    /// destination off-main, then removes the row and dispatches the result — or, when the
    /// scan throws, leaves a failed row in its place so the operation never just vanishes.
    /// The scan is tracked as a preparation so a shutdown cancels and awaits it rather than
    /// tearing it down mid-listing.
    /// - Parameters:
    ///   - direction: The operation being prepared.
    ///   - name: The failed row's title, should the scan throw.
    ///   - bucket: The destination bucket.
    ///   - key: The destination prefix.
    ///   - window: The browser window to ask in, should the scan find conflicts.
    ///   - scan: The expansion + destination scan, returning the prepared operation, or `nil`
    ///     to abandon it (having reported why, where the user needs to know).
    private func scanForConflicts(
        _ direction: TransferDirection, name: String, bucket: String, key: String, window: UUID,
        scan: @escaping @MainActor () async throws -> PreparedConflict?
    ) {
        let checkingID = UUID()
        transfers.insert(
            TransferItem(id: checkingID, direction: direction, fileName: "Checking for conflicts…",
                         bucket: bucket, key: key, state: .checking),
            at: 0
        )
        prepare { [weak self] in
            do {
                let prepared = try await scan()
                guard let self else { return }
                transfers.removeAll { $0.id == checkingID }
                if let prepared { dispatch(prepared, window: window) }
            } catch {
                guard let self else { return }
                transfers.removeAll { $0.id == checkingID }
                // A cancelled scan means the app is shutting down — not a failure to show.
                guard !(error is CancellationError) else { return }
                reportFailure(S3Error.message(for: error), direction: direction,
                              fileName: name, bucket: bucket, key: key)
            }
        }
    }

    /// Runs a scanned operation straight away when nothing conflicts (as if the user chose
    /// Replace with nothing to replace), or queues a Replace/Skip prompt for it in `window`.
    ///
    /// An operation whose window has closed meanwhile is cancelled instead of prompting: its
    /// question has nowhere to be asked, and closing the window cancels the ones it was already
    /// asking (see `windowClosed`).
    private func dispatch(_ prepared: PreparedConflict, window: UUID) {
        guard !prepared.conflicts.isEmpty else {
            apply(.replaceConflicts, to: prepared)
            return
        }
        guard openWindows.contains(window) else {
            apply(.cancel, to: prepared)
            return
        }
        let request = ConflictRequest(id: UUID(), conflictCount: prepared.conflicts.count,
                                      totalCount: prepared.total, windowID: window)
        conflicts.enqueue(request, payload: prepared)
    }

    /// Records that a browser window is open, so its operations can ask it their questions.
    func windowOpened(_ window: UUID) {
        openWindows.insert(window)
    }

    /// Records that a browser window has closed, cancelling the questions it was asking: the
    /// operations waiting on them don't start.
    func windowClosed(_ window: UUID) {
        openWindows.remove(window)
        conflicts.cancel { $0.windowID == window }
    }

    /// Answers the prompt for `id`. A no-op once that prompt is settled, so a late answer can
    /// never resolve a different one.
    /// - Parameters:
    ///   - id: The request the answer was given for.
    ///   - resolution: The user's answer.
    func resolveConflict(_ id: ConflictRequest.ID, with resolution: ConflictResolution) {
        conflicts.resolve(id, with: resolution)
    }

    /// Reports that the prompt's dialog closed; a prompt closed without an answer is cancelled.
    func conflictPromptClosed() {
        conflicts.promptClosed()
    }

    private func apply(_ resolution: ConflictResolution, to prepared: PreparedConflict) {
        let skip: Set<String>
        switch resolution {
        case .cancel:
            if case .upload(let upload) = prepared { upload.units.forEach { release($0.access) } }
            return
        case .replaceConflicts:
            skip = []
        case .skipConflicts:
            skip = prepared.conflicts
        }
        switch prepared {
        case .upload(let upload): enqueueUpload(upload, skip: skip)
        case .copy(let copy): enqueueCopy(copy, skip: skip)
        case .move(let move): enqueueMove(move, skip: skip)
        }
    }

    // MARK: Controls

    /// Whether a failed transfer can be retried.
    func canRetry(_ item: TransferItem) -> Bool {
        if case .failed = item.state { return retryActions[item.id] != nil }
        return false
    }

    /// Re-runs a failed transfer, removing its old row.
    /// - Parameters:
    ///   - id: The failed transfer.
    ///   - window: The browser window the Retry was clicked in, where any prompt is asked.
    func retry(_ id: UUID, window: UUID) {
        guard let action = retryActions.removeValue(forKey: id) else { return }
        transfers.removeAll { $0.id == id }
        action(window)
    }

    /// Cancels the transfer `id`, wherever it is in its life. A row still queued (or in the
    /// prepare/retain window before it) is finished as cancelled and its resources released;
    /// a running one is cancelled cooperatively.
    /// - Parameter id: The transfer id to cancel.
    func cancel(_ id: UUID) {
        retryActions[id] = nil
        queue.cancel(id)
    }

    func clearFinished() {
        transfers.removeAll(where: \.isFinished)
        let live = Set(transfers.map(\.id))
        retryActions = retryActions.filter { live.contains($0.key) }
    }

    /// Cancels every in-flight preparation and transfer and waits for them to unwind, so
    /// nothing is left holding a scoped file or a retained session. Runs at app termination
    /// before the clients are torn down.
    func cancelAll() async {
        let scans = Array(preparations.values)
        scans.forEach { $0.cancel() }
        for scan in scans { await scan.value }
        // Unanswered prompts release the files their uploads hold open.
        conflicts.cancelAll()
        // Drained before the queue, so a scan in flight can't append new work behind it.
        await queue.cancelAll()
    }

    func reveal(_ item: TransferItem) {
        guard let url = item.localURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: Queue

    /// Admits, inserts, retains, and submits a transfer.
    ///
    /// `admit` runs synchronously before any `await`, so a cancel arriving while the session
    /// is being retained is recorded against the id rather than lost; the row appears only
    /// once admitted, and its session handles and scoped access are released the moment it
    /// reaches a terminal state (including a cancel during retain, or a shutdown).
    /// - Parameters:
    ///   - item: The transfer row to show; inserted at the top of the list.
    ///   - onSuccess: Invoked on the main actor if the transfer completes successfully.
    ///   - onOutcome: Invoked on the main actor exactly once with how the transfer ended —
    ///     including when it never got to run — so a caller can await it.
    ///   - retry: Re-runs the transfer from its original inputs, registered so a failed row can
    ///     be retried. `nil` for transfers that can't be re-run (uploads).
    ///   - access: Scoped file access to hold for the transfer's duration, if any.
    ///   - tickets: The sessions to keep open for the transfer's duration.
    ///   - immediate: Whether to start at once rather than wait for a free slot (see
    ///     `TransferQueue.submit`).
    ///   - operation: The work to run.
    private func start(_ item: TransferItem, onSuccess: (() -> Void)? = nil,
                       onOutcome: ((TransferOutcome) -> Void)? = nil,
                       retry: Retry? = nil,
                       access: ScopedAccess? = nil, tickets: [SessionTicket],
                       immediate: Bool = false,
                       operation: @escaping Operation) {
        let id = item.id
        guard queue.admit(id) else {
            release(access)
            onOutcome?(.cancelled)
            return
        }
        // Registered only once admitted, so a refused admission (shutdown) can't strand a
        // retry thunk for a row that never appears.
        if let retry { retryActions[id] = retry }
        transfers.insert(item, at: 0)

        // Built out here rather than in the task below: the queue keeps them until the
        // transfer finishes, so they hold the coordinator weakly, while the short-lived task
        // can hold it strongly.
        let onProgress: (TransferProgress) -> Void = { [weak self] progress in
            self?.update(id) {
                $0.state = .running(progress.fraction)
                $0.detail = progress.detail
            }
        }
        let onFinish: (TransferOutcome) -> Void = { [weak self] outcome in
            self?.finish(id: id, outcome: outcome, onSuccess: onSuccess)
            onOutcome?(outcome)
        }

        Task {
            var handles: [UUID] = []
            do {
                for ticket in tickets {
                    handles.append(try await s3.retain(ticket.connection, credentials: ticket.credentials))
                }
            } catch {
                await release(handles)
                release(access)
                // A cancel arriving during the retain wins over the retain error itself.
                let wasCancelled = queue.abandon(id)
                let message = S3Error.message(for: error)
                update(id) {
                    $0.state = wasCancelled ? .cancelled : .failed(message)
                    $0.detail = nil
                }
                onOutcome?(wasCancelled ? .cancelled : .failed(message))
                return
            }

            transferHandles[id] = handles
            if let access { transferAccess[id] = access }

            let submitted = queue.submit(id: id, immediate: immediate, operation: operation,
                                         onProgress: onProgress, onFinish: onFinish)
            if !submitted {
                // Cancelled between admit and submit: release what this call acquired.
                transferHandles[id] = nil
                transferAccess[id] = nil
                await release(handles)
                release(access)
                update(id) { $0.state = .cancelled; $0.detail = nil }
                onOutcome?(.cancelled)
            }
        }
    }

    /// Applies a transfer's terminal outcome: updates its row, releases its resources, and
    /// runs its success hook.
    private func finish(id: UUID, outcome: TransferOutcome, onSuccess: (() -> Void)?) {
        switch outcome {
        case .completed:
            onSuccess?()
            retryActions[id] = nil
            update(id) { $0.state = .completed; $0.detail = nil }
        case .cancelled:
            update(id) { $0.state = .cancelled; $0.detail = nil }
        case .failed(let message):
            update(id) { $0.state = .failed(message); $0.detail = nil }
        }
        release(transferAccess.removeValue(forKey: id))
        if let handles = transferHandles.removeValue(forKey: id) {
            Task { await release(handles) }
        }
    }

    /// Runs a prepare-then-enqueue flow (a conflict scan) as a tracked task, so it can be
    /// cancelled and awaited at shutdown rather than being torn down mid-scan with a session
    /// still retained.
    /// - Parameter body: The preparation work to run.
    private func prepare(_ body: @escaping @MainActor () async -> Void) {
        let id = UUID()
        preparations[id] = Task { [weak self] in
            await body()
            self?.preparations[id] = nil
        }
    }

    /// Releases the pooled sessions behind `handles`.
    private func release(_ handles: [UUID]) async {
        for handle in handles { await s3.release(handle) }
    }

    private func release(_ access: ScopedAccess?) {
        if let access, access.didStart { access.url.stopAccessingSecurityScopedResource() }
    }

    private func update(_ id: UUID, _ mutate: (inout TransferItem) -> Void) {
        guard let index = transfers.firstIndex(where: { $0.id == id }) else { return }
        mutate(&transfers[index])
    }
}
