//
//  TransferEngine.swift
//  Windlass
//

import Foundation
import os

/// The pure, `nonisolated` transfer algorithms behind `TransferCoordinator`: expanding a
/// selection into concrete key pairs, scanning a destination for conflicts, and executing
/// copies, moves, and folder uploads through `S3Service`.
///
/// Holds no state and no main-actor bookkeeping, so it can be unit-tested against an
/// `S3Service` directly. The coordinator layers row tracking, session tickets, and the
/// conflict-prompt queue on top.
///
/// The entry points are `@concurrent`, so they run on the global executor rather than on their
/// caller's actor: the coordinator calls them from the main actor, and a selection can expand to
/// hundreds of thousands of keys. For the same reason the scans only list inside
/// `S3Service.withSessions` — whose body runs on the service's actor — and do the set work
/// after it returns.
nonisolated enum TransferEngine {
    /// A concrete (source object → destination key) copy, possibly across buckets/connections.
    struct CopyPair: Sendable {
        let srcBucket: String
        let srcKey: String
        let destKey: String
        /// The source object's size in bytes, when its listing or row reported one.
        let size: Int64?
        /// The source object's storage class, when its listing or row reported one.
        let storageClass: String?
    }

    /// A concrete (source key → destination key) move within one bucket.
    struct MovePair: Sendable {
        let srcKey: String
        let destKey: String
        /// The source object's storage class, when its listing or row reported one.
        let storageClass: String?
    }

    /// A selected item paired with the destination key (object) or prefix (folder, ends in
    /// "/") it should land at — the input to off-main folder expansion.
    struct MoveSpec: Sendable { let item: S3Item; let destBase: String }

    /// Files of a single folder uploaded concurrently (each request is still gated by
    /// `S3Service`'s shared upload semaphore).
    static let folderUploadConcurrency = 32

    /// Server-side copies one move, rename, or same-connection copy runs at once. Each is a
    /// single request the provider does the work for, so a large selection is bound by round
    /// trips rather than bandwidth; overlapping a handful cuts that without courting the
    /// provider's request throttling (which Soto retries).
    static let serverCopyConcurrency = 8

    /// Copies between sessions in flight at once (see `copyTheLongWay`). Their uploads also share
    /// `S3Service`'s upload semaphore.
    static let longWayConcurrency = 8

    /// The most object bytes copies between sessions keep in flight at once. Each is downloaded
    /// in full before it's uploaded, so this bounds the temp space they take together.
    static let longWayByteBudget: Int64 = 512 * 1024 * 1024

    private static let logger = Logger(category: "transfers")

    // MARK: Cross-connection copy / move

    /// Expands the selection into object pairs and scans the destination for existing keys
    /// (the conflict set), holding source/destination sessions in the shared pool for the
    /// scan.
    /// - Parameters:
    ///   - s3: The shared S3 service.
    ///   - items: The selected objects, folders, and/or buckets to copy.
    ///   - sourceBucket: The bucket the selection lives in, when the items don't carry their own.
    ///   - source: The source connection and its credentials.
    ///   - destBucket: The destination bucket.
    ///   - destPrefix: The destination folder prefix.
    ///   - destination: The destination connection and its credentials.
    /// - Returns: The expanded pairs and the subset of destination keys that already exist.
    /// - Throws: When the source or destination can't be listed completely. A destination
    ///   scan that fails must not read as "no conflicts" — the copy would then overwrite
    ///   objects the user was never asked about. `TransferError.destinationCollision` when two
    ///   pairs would write the same key — buckets poured into one folder that both hold it — as
    ///   the copies would race, and a move would then delete both sources.
    @concurrent static func prepareCopy(
        s3: S3Service, items: [S3Item], sourceBucket: String?, source: SessionTicket,
        destBucket: String, destPrefix: String, destination: SessionTicket
    ) async throws -> (pairs: [CopyPair], conflicts: Set<String>) {
        let (pairs, existing) = try await s3.withSessions([source, destination]) { ids in
            let srcID = ids[0], dstID = ids[1]
            let pairs = try await expandPairs(s3: s3, connectionID: srcID, items: items,
                                              sourceBucket: sourceBucket, destPrefix: destPrefix)
            let existing = try await s3.listAllKeys(connectionID: dstID, bucket: destBucket, prefix: destPrefix)
            return (pairs, existing)
        }
        if let key = firstDuplicate(in: pairs.lazy.map(\.destKey)) {
            throw TransferError.destinationCollision(key: key)
        }
        let existingKeys = try existing.requireComplete(for: "copy to “\(destBucket)”")
        return (pairs, Set(pairs.map(\.destKey)).intersection(existingKeys))
    }

    /// The first key that occurs more than once in `keys`, or `nil` when they are all distinct.
    static func firstDuplicate(in keys: some Sequence<String>) -> String? {
        var seen = Set<String>()
        for key in keys {
            if !seen.insert(key).inserted { return key }
        }
        return nil
    }

    /// Flattens the selection into concrete (source object → destination key) pairs, listing
    /// folder and bucket subtrees.
    /// - Parameters:
    ///   - s3: The shared S3 service.
    ///   - connectionID: The retained source session handle.
    ///   - items: The selected objects, folders, and/or buckets.
    ///   - sourceBucket: The bucket the selection lives in, when the items don't carry their own.
    ///   - destPrefix: The destination folder prefix.
    /// - Returns: One pair per source object, with its size wherever the listing or row gave one.
    /// - Throws: The listing error when a folder or bucket subtree can't be enumerated completely.
    @concurrent static func expandPairs(
        s3: S3Service, connectionID: UUID, items: [S3Item], sourceBucket: String?, destPrefix: String
    ) async throws -> [CopyPair] {
        var pairs: [CopyPair] = []
        for item in items {
            switch item.kind {
            case .object:
                guard let bucket = item.bucket ?? sourceBucket else { continue }
                pairs.append(CopyPair(srcBucket: bucket, srcKey: item.key, destKey: destPrefix + item.name,
                                      size: item.size, storageClass: item.storageClass))
            case .folder:
                guard let bucket = item.bucket ?? sourceBucket else { continue }
                let listing = try await s3.listAllKeys(connectionID: connectionID, bucket: bucket, prefix: item.key)
                for key in try listing.requireComplete(for: "copy “\(item.name)”") {
                    pairs.append(CopyPair(srcBucket: bucket, srcKey: key,
                                          destKey: S3Path.rebase(key: key, from: item.key,
                                                                 to: destPrefix + item.name + "/"),
                                          size: listing.sizes[key], storageClass: listing.storageClasses[key]))
                }
            case .bucket:
                // Migrating a whole bucket copies its contents straight into the
                // destination (`destPrefix`) — no enclosing folder named after the
                // source bucket. (A folder source, above, keeps its own name.)
                let listing = try await s3.listAllKeys(connectionID: connectionID, bucket: item.name, prefix: "")
                for key in try listing.requireComplete(for: "copy bucket “\(item.name)”") {
                    pairs.append(CopyPair(srcBucket: item.name, srcKey: key,
                                          destKey: S3Path.rebase(key: key, from: "", to: destPrefix),
                                          size: listing.sizes[key], storageClass: listing.storageClasses[key]))
                }
            }
        }
        return pairs
    }

    /// Copies the pre-expanded pairs through the shared pool, deleting the sources afterward
    /// when `move` is set. The caller (the transfer's tickets) keeps both connections' sessions
    /// alive.
    ///
    /// When both ends resolve to the *same* session the server can copy directly, so no bytes
    /// travel through the client — a bucket-to-bucket migration becomes near-instant. Those
    /// copies run several at a time. Anything else (and any pair the server refuses) goes the
    /// long way, downloaded and then uploaded (see `copyTheLongWay`), which is what makes
    /// cross-provider and cross-account copies work at all.
    /// - Parameters:
    ///   - pairs: The (source → destination) pairs to copy.
    ///   - s3: The shared S3 service.
    ///   - srcConnectionID: The retained source session handle.
    ///   - dstConnectionID: The retained destination session handle.
    ///   - destBucket: The destination bucket every pair lands in.
    ///   - move: Whether to delete each source after all copies succeed.
    ///   - progress: Invoked with fractional progress and a running-count detail line.
    /// - Throws: The first copy error, or `TransferError.moveSourcesNotDeleted` when a move's
    ///   copies land but some sources can't be deleted.
    @concurrent static func copyPairs(
        _ pairs: [CopyPair], s3: S3Service, srcConnectionID: UUID, dstConnectionID: UUID,
        destBucket: String, move: Bool,
        progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws {
        let total = pairs.count
        guard total > 0 else {
            progress(TransferProgress(fraction: 1, detail: nil))
            return
        }
        let tally = CombinedProgress(total: total) { fraction, copied in
            progress(TransferProgress(fraction: fraction,
                                      detail: Formatters.progress("Copied", done: copied, of: total)))
        }
        let indexed = Array(pairs.enumerated())

        // The pairs that have to go the long way: all of them across sessions, otherwise only
        // the ones the server refuses to copy itself.
        var longWay = indexed
        if srcConnectionID == dstConnectionID {
            var refused: [Int] = []
            try await withBoundedTaskGroup(limit: serverCopyConcurrency, items: indexed) { (index, pair) -> Int? in
                try Task.checkCancellation()
                do {
                    try await s3.copyObject(connectionID: dstConnectionID,
                                            sourceBucket: pair.srcBucket, sourceKey: pair.srcKey,
                                            destBucket: destBucket, destinationKey: pair.destKey,
                                            storageClass: pair.storageClass) {
                        tally.advance(index, to: $0)
                    }
                    tally.finish(index)
                    return nil
                } catch {
                    if error is CancellationError { throw error }
                    // Not every S3-compatible provider copies on the server side. Send the pair
                    // the long way rather than failing the whole transfer.
                    logger.info("""
                        server-side copy failed for \(pair.srcKey, privacy: .public), \
                        falling back to download→upload: \(error.localizedDescription, privacy: .public)
                        """)
                    return index
                }
            } onResult: { refusedIndex in
                if let refusedIndex { refused.append(refusedIndex) }
            }
            longWay = refused.map { indexed[$0] }
        }
        if !longWay.isEmpty {
            try await copyTheLongWay(longWay, s3: s3, srcConnectionID: srcConnectionID,
                                     dstConnectionID: dstConnectionID, destBucket: destBucket, tally: tally)
        }

        // Move = delete the sources, only after every copy has succeeded. A delete failure
        // must not be swallowed: the copy already landed, but the source still exists, so the
        // "move" is really a copy — surface that instead of reporting success.
        if move {
            // A source that is also one of the batch's destinations now holds a copy: deleting
            // it would delete what was just written. (`TransferCoordinator.transfer` sends moves
            // within one bucket elsewhere, so this is the last line of defence.)
            let written = srcConnectionID == dstConnectionID ? Set(pairs.map(\.destKey)) : []
            // Batch by source bucket so a large folder is one `deleteObjects` (itself chunked to
            // 1000) per bucket rather than one request per object. If a bucket's batch fails, its
            // keys are counted as undeleted — the reported total is approximate, but the
            // "sources remain at the origin" outcome is never masked.
            var failedCount = 0
            for (bucket, bucketPairs) in Dictionary(grouping: pairs, by: \.srcBucket) {
                let keys = bucketPairs.map(\.srcKey).filter { bucket != destBucket || !written.contains($0) }
                guard !keys.isEmpty else { continue }
                do {
                    try await s3.deleteObjects(connectionID: srcConnectionID, bucket: bucket, keys: keys)
                } catch {
                    logger.error("move: failed to delete \(keys.count) source(s) in bucket \(bucket, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    failedCount += keys.count
                }
            }
            if failedCount > 0 {
                throw TransferError.moveSourcesNotDeleted(count: failedCount)
            }
        }
    }

    /// Copies pairs the long way: each source downloaded to a temp file, then uploaded.
    ///
    /// Several run side by side, smallest first, while the objects in flight add up to no more
    /// than `longWayByteBudget` — so a migration of many small files overlaps its round trips,
    /// while an object bigger than the budget (or of unknown size) is copied on its own and needs
    /// no more temp space than a one-at-a-time copy ever did.
    ///
    /// Each upload carries the headers its download returned — content type, cache and encoding
    /// headers, user metadata — so a copy serves exactly as its source did. The storage class
    /// stays too, within one session; across sessions it's left to the destination's default,
    /// since providers name their classes differently. Tags aren't copied either way here: many
    /// providers don't support them.
    /// - Parameters:
    ///   - pairs: The pairs to copy, each with its index in `tally`.
    ///   - s3: The shared S3 service.
    ///   - srcConnectionID: The retained source session handle.
    ///   - dstConnectionID: The retained destination session handle.
    ///   - destBucket: The destination bucket every pair lands in.
    ///   - tally: Where each pair reports its progress — half for the download, half the upload.
    /// - Throws: The first download or upload error, after the copies in flight unwind.
    private static func copyTheLongWay(
        _ pairs: [(offset: Int, element: CopyPair)], s3: S3Service, srcConnectionID: UUID,
        dstConnectionID: UUID, destBucket: String, tally: CombinedProgress
    ) async throws {
        // One directory for the batch, under the scratch root, so even a copy cut short by a
        // crash leaves nothing past the next launch.
        let scratch = try TempScratch.newDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        let sameSession = srcConnectionID == dstConnectionID
        let smallestFirst = pairs.sorted { ($0.element.size ?? .max) < ($1.element.size ?? .max) }
        try await withBoundedTaskGroup(limit: longWayConcurrency, weightLimit: longWayByteBudget,
                                       weight: { $0.element.size ?? .max }, items: smallestFirst) { index, pair in
            try Task.checkCancellation()
            let temp = scratch.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: temp) }
            var headers = try await s3.download(connectionID: srcConnectionID, bucket: pair.srcBucket,
                                                key: pair.srcKey, to: temp) {
                tally.advance(index, to: $0 * 0.5)
            }
            if headers.contentType == nil {
                headers.contentType = ObjectHeaders(forFileNamed: pair.destKey).contentType
            }
            try await s3.upload(connectionID: dstConnectionID, localURL: temp, bucket: destBucket,
                                key: pair.destKey, headers: headers,
                                storageClass: sameSession ? pair.storageClass : nil) {
                tally.advance(index, to: 0.5 + $0 * 0.5)
            }
            tally.finish(index)
        }
    }

    // MARK: Same-bucket move / rename

    /// Expands the selection into source→destination key pairs and scans the destination
    /// for existing keys (the conflict set), holding the session in the pool for the scan.
    /// - Parameters:
    ///   - s3: The shared S3 service.
    ///   - ticket: The connection and its credentials.
    ///   - bucket: The bucket the move runs in.
    ///   - specs: The selected items paired with their destination bases.
    ///   - scanPrefix: The destination prefix to scan for existing keys.
    /// - Returns: The expanded pairs and the conflict set (destinations that already exist,
    ///   plus intra-selection collisions).
    /// - Throws: When the selection or destination can't be listed completely. A failed
    ///   destination scan must not read as "no conflicts" — the move would then overwrite
    ///   objects the user was never asked about.
    @concurrent static func prepareMove(
        s3: S3Service, ticket: SessionTicket, bucket: String,
        specs: [MoveSpec], scanPrefix: String
    ) async throws -> (pairs: [MovePair], conflicts: Set<String>) {
        let (pairs, existing) = try await s3.withSessions([ticket]) { ids in
            let id = ids[0]
            let pairs = try await expandMovePairs(s3: s3, connectionID: id, bucket: bucket, specs: specs)
            let existing = try await s3.listAllKeys(connectionID: id, bucket: bucket, prefix: scanPrefix)
            return (pairs, existing)
        }
        let existingKeys = try existing.requireComplete(for: "move within “\(bucket)”")
        let srcKeys = Set(pairs.map(\.srcKey))
        let destKeys = Set(pairs.map(\.destKey))
        // Two kinds of conflict, both surfaced to the user (Replace/Skip) like an
        // upload overwrite:
        //  1. a destination that already holds an existing object, and
        //  2. an *intra-selection* collision — a destination that is another pair's
        //     source (a swap/shuffle within the selection). These aren't in `existing`
        //     when the colliding source sits outside `scanPrefix`, so union them in.
        // (expandMovePairs guarantees src != dest per pair, so `srcKeys ∩ destKeys`
        // is exactly the cross-pair collisions — never a harmless self-move.)
        let intraCollisions = srcKeys.intersection(destKeys)
        let conflicts = destKeys.intersection(existingKeys).union(intraCollisions)
        return (pairs, conflicts)
    }

    /// Flattens the selection into concrete (source key → destination key) pairs, listing
    /// folder subtrees. No-op self-moves and folder-into-itself moves are dropped.
    /// - Parameters:
    ///   - s3: The shared S3 service.
    ///   - connectionID: The retained session handle.
    ///   - bucket: The bucket the move runs in.
    ///   - specs: The selected items paired with their destination bases.
    /// - Returns: One pair per source object, excluding no-op moves.
    /// - Throws: The listing error when a folder subtree can't be enumerated completely.
    @concurrent static func expandMovePairs(
        s3: S3Service, connectionID: UUID, bucket: String, specs: [MoveSpec]
    ) async throws -> [MovePair] {
        var pairs: [MovePair] = []
        for spec in specs {
            switch spec.item.kind {
            case .object:
                guard spec.destBase != spec.item.key else { continue }
                pairs.append(MovePair(srcKey: spec.item.key, destKey: spec.destBase,
                                      storageClass: spec.item.storageClass))
            case .folder:
                let oldPrefix = spec.item.key, newPrefix = spec.destBase
                guard newPrefix != oldPrefix, !newPrefix.hasPrefix(oldPrefix) else { continue }
                let listing = try await s3.listAllKeys(connectionID: connectionID, bucket: bucket, prefix: oldPrefix)
                for key in try listing.requireComplete(for: "move “\(spec.item.name)”") {
                    pairs.append(MovePair(srcKey: key, destKey: S3Path.rebase(key: key, from: oldPrefix, to: newPrefix),
                                          storageClass: listing.storageClasses[key]))
                }
            case .bucket:
                continue
            }
        }
        return pairs
    }

    /// Server-side copies each pair, then deletes the sources once every copy has succeeded, so a
    /// failure or cancel never loses data: at worst it leaves copies at the destination — and,
    /// should it stop after replacing a key that was itself moving, that key's original under a
    /// temporary name, which the error names.
    ///
    /// Handles intra-selection key collisions (a destination that is also another pair's
    /// source — swaps, shuffles, X→B/B→Y chains): such sources are first snapshotted to
    /// unique temp keys so a write can't clobber a not-yet-copied source, and the final
    /// delete removes only sources that aren't themselves destinations (those now hold new
    /// content) plus the temp snapshots. When there is no overlap this reduces to a plain
    /// copy-then-delete.
    ///
    /// The snapshots, then the copies, each run several at a time: within a phase no request
    /// reads a key another one writes. The phases themselves must not overlap, since a copy may
    /// read a snapshot.
    /// - Parameters:
    ///   - pairs: The (source → destination) pairs to move.
    ///   - s3: The shared S3 service.
    ///   - connectionID: The retained session handle.
    ///   - bucket: The bucket the move runs in.
    ///   - progress: Invoked with fractional progress and a running-count detail line.
    /// - Throws: The first copy error, after the temp snapshots are cleaned up — or, when some
    ///   had to be kept, `TransferError.moveInterrupted` naming them.
    @concurrent static func movePairs(
        _ pairs: [MovePair], s3: S3Service, connectionID: UUID, bucket: String,
        progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws {
        let total = pairs.count
        guard total > 0 else { progress(TransferProgress(fraction: 1, detail: nil)); return }

        let plan = MovePlan(
            pairs: pairs.map { (source: $0.srcKey, destination: $0.destKey) },
            tempKey: { "\($0).windlass-move-tmp-\(UUID().uuidString)" }
        )
        let snapshots = Array(plan.snapshots)
        let temps = snapshots.map { $0.value }
        // Each source's storage class, which its final copy keeps. Snapshots don't: they are read
        // straight back, which an archived snapshot couldn't be, and an infrequent-access one
        // would be billed its minimum storage duration for the few seconds it exists.
        let storageClasses = Dictionary(pairs.compactMap { pair in pair.storageClass.map { (pair.srcKey, $0) } },
                                        uniquingKeysWith: { first, _ in first })
        // Snapshotting and copying share the first 90% of the bar, by their share of the
        // requests, so it advances from the very first one rather than only once copying starts.
        let snapshotShare = 0.9 * Double(snapshots.count) / Double(snapshots.count + plan.copies.count)
        let snapshotProgress = CombinedProgress(total: snapshots.count) { fraction, _ in
            progress(TransferProgress(fraction: fraction * snapshotShare, detail: "Preparing…"))
        }
        let copyProgress = CombinedProgress(total: plan.copies.count) { fraction, copied in
            progress(TransferProgress(fraction: snapshotShare + fraction * (0.9 - snapshotShare),
                                      detail: Formatters.progress("Copied", done: copied, of: total)))
        }
        // The keys a copy has been sent to, and whether every copy has landed — what decides,
        // should the move fail, which snapshots may be the last copy of an original.
        let targeted = OSAllocatedUnfairLock(initialState: Set<String>())
        var copiesLanded = false

        do {
            // Phase 0: snapshot sources that are also destinations to temp keys. Each writes
            // its own temp key from a source no snapshot writes.
            try await withBoundedTaskGroup(limit: serverCopyConcurrency, items: Array(snapshots.enumerated())) { index, snapshot in
                try Task.checkCancellation()
                try await s3.copyObject(connectionID: connectionID, bucket: bucket,
                                        sourceKey: snapshot.key, destinationKey: snapshot.value) {
                    snapshotProgress.advance(index, to: $0)
                }
                snapshotProgress.finish(index)
            }
            // Each copy writes its own destination, and reads a source no copy writes — any
            // source that is also a destination now reads from its snapshot instead.
            try await withBoundedTaskGroup(limit: serverCopyConcurrency, items: Array(plan.copies.enumerated())) { index, copy in
                try Task.checkCancellation()
                targeted.withLock { _ = $0.insert(copy.destination) }
                try await s3.copyObject(connectionID: connectionID, bucket: bucket,
                                        sourceKey: copy.source, destinationKey: copy.destination,
                                        storageClass: storageClasses[plan.original(of: copy.source)]) {
                    copyProgress.advance(index, to: $0)
                }
                copyProgress.finish(index)
            }
            copiesLanded = true

            progress(TransferProgress(fraction: 0.9, detail: "Removing originals…"))
            let toDelete = Array(plan.deletions)
            if !toDelete.isEmpty {
                try await s3.deleteObjects(connectionID: connectionID, bucket: bucket, keys: toDelete)
            }
        } catch {
            // Clean up the temp snapshots on any failure — including the delete phase. Run
            // detached and uncancelled: on a user cancel the current task is already cancelled,
            // so an inline delete would throw on its first cancellation check and leave the temps
            // behind. The transfer holds its session reference for its whole lifetime, so the
            // client stays alive.
            //
            // All but the snapshots of keys a copy may already have replaced: until every copy
            // has landed, such a snapshot may be the only copy left of its key's original. Those
            // are kept, and named in the error. "May have replaced" means a copy was sent there,
            // as one cut short can still complete on the server.
            let replaced = copiesLanded ? [] : targeted.withLock { $0 }
            let kept = Set(snapshots.lazy.filter { replaced.contains($0.key) }.map(\.value))
            let removable = temps.filter { !kept.contains($0) }
            if !removable.isEmpty {
                await runUncancellableCleanup {
                    _ = try? await s3.deleteObjects(connectionID: connectionID, bucket: bucket,
                                                    keys: removable)
                }
            }
            guard kept.isEmpty else {
                let reason = error is CancellationError ? "The move was cancelled." : S3Error.message(for: error)
                throw TransferError.moveInterrupted(reason: reason, kept: kept.sorted())
            }
            throw error
        }
        progress(TransferProgress(fraction: 1, detail: Formatters.progress("Moved", done: total, of: total)))
    }

    // MARK: Upload

    /// The keys already under `prefix` in `bucket` — the conflict scan before an upload —
    /// holding the destination's session in the pool for the scan.
    /// - Parameters:
    ///   - s3: The shared S3 service.
    ///   - ticket: The destination connection and its credentials.
    ///   - bucket: The destination bucket.
    ///   - prefix: The destination folder prefix.
    /// - Returns: Every key under `prefix`.
    /// - Throws: When the destination can't be listed completely. A failed scan must not read
    ///   as "no conflicts" — the upload would then overwrite objects the user was never asked
    ///   about.
    @concurrent static func existingKeys(
        s3: S3Service, ticket: SessionTicket, bucket: String, prefix: String
    ) async throws -> Set<String> {
        let listing = try await s3.withSessions([ticket]) { ids in
            try await s3.listAllKeys(connectionID: ids[0], bucket: bucket, prefix: prefix)
        }
        return try listing.requireComplete(for: "upload to “\(bucket)”")
    }

    // MARK: Folder upload

    /// Uploads a folder's files concurrently (bounded window), reporting aggregate progress
    /// and an "Uploaded N of M" detail line. A file that fails after retries is skipped so
    /// the rest continue — unless the error is fatal (auth/connectivity/unknown), which aborts.
    /// - Parameters:
    ///   - s3: The shared S3 service.
    ///   - connectionID: The retained session handle.
    ///   - bucket: The destination bucket.
    ///   - entries: The files to upload, each with its destination key and size.
    ///   - progress: Invoked with aggregate fractional progress and a count detail line.
    /// - Throws: A fatal (non-skippable) upload error, which aborts the whole folder.
    @concurrent static func uploadEntries(
        s3: S3Service, connectionID: UUID, bucket: String, entries: [UploadEntry],
        progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws {
        let tally = FileBatchProgress(sizes: entries.map(\.size), verb: "Uploaded", report: progress)

        try await withBoundedTaskGroup(limit: folderUploadConcurrency,
                                       items: Array(entries.enumerated())) { indexed in
            let (index, entry) = indexed
            let headers = ObjectHeaders(forFileNamed: entry.url.lastPathComponent)
            do {
                try await s3.upload(connectionID: connectionID, localURL: entry.url, bucket: bucket, key: entry.key, headers: headers) { fileFraction in
                    tally.advance(index, to: fileFraction)
                }
                tally.finish(index)
            } catch let error where RetryPolicy.isSkippableUploadError(error) {
                logger.warning("Skipped \(entry.key, privacy: .public): \(error.localizedDescription, privacy: .public)")
                tally.skip(index)
            }
        }

        let finalSkipped = tally.skipped
        progress(TransferProgress(fraction: 1.0,
                                  detail: finalSkipped > 0 ? "\(Formatters.count(finalSkipped, "file")) skipped" : nil))
    }

    // MARK: Folder download

    /// Objects of one folder download in flight at once. A folder is usually many small
    /// objects, so one at a time would be almost all round-trip latency; the window keeps a
    /// huge one from opening thousands of sockets.
    static let folderDownloadConcurrency = 8

    /// Downloads every object under `prefix` into a new folder at `root`, reproducing the
    /// folders between them — empty ones included — as `DownloadPlan` lays them out. Reports
    /// progress by bytes, with a "Downloaded N of M files" detail line.
    ///
    /// `root` is created exclusively: should anything already be there, the download fails
    /// rather than write into it. Having created it, the download owns it, so a failure or
    /// cancellation removes it, along with whatever had been downloaded into it.
    ///
    /// Keys that can't be placed safely on disk (see `DownloadPlan`) are left out and logged.
    /// - Parameters:
    ///   - s3: The shared S3 service.
    ///   - connectionID: The open session to read through.
    ///   - memberID: The owning member, when `connectionID` is an aggregate connection's own
    ///     session rather than one already resolved to a member.
    ///   - bucket: The bucket to read from.
    ///   - prefix: The folder to download, ending in "/", or "" for the whole bucket.
    ///   - root: The local folder to create and download into.
    ///   - progress: Invoked with aggregate fractional progress and a detail line.
    /// - Throws: `CancellationError` when cancelled, `S3Error.partialListing` when the provider
    ///   can't list the whole folder — a download the user can't see into must not quietly be
    ///   missing files — otherwise the first listing, download, or file-system error.
    @concurrent static func downloadTree(
        s3: S3Service, connectionID: UUID, memberID: UUID? = nil, bucket: String, prefix: String,
        to root: URL, progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: false)
        do {
            progress(TransferProgress(fraction: 0, detail: "Listing files…"))
            let listing = try await s3.listAllKeys(connectionID: connectionID, bucket: bucket,
                                                   prefix: prefix, memberID: memberID)
            let keys = try listing.requireComplete(for: "download “\(root.lastPathComponent)”")
            let plan = DownloadPlan.make(keys: keys, sizes: listing.sizes, prefix: prefix)
            if !plan.skipped.isEmpty {
                logger.warning("""
                    download: left out \(plan.skipped.count) key(s) under \(prefix, privacy: .public) \
                    that can't be saved safely, e.g. \(plan.skipped[0], privacy: .public)
                    """)
            }
            for directory in plan.directories {
                try fileManager.createDirectory(at: DownloadPlan.url(of: directory, in: root),
                                                withIntermediateDirectories: true)
            }

            let tally = FileBatchProgress(sizes: plan.files.map(\.size), verb: "Downloaded", report: progress)
            try await withBoundedTaskGroup(limit: folderDownloadConcurrency,
                                           items: Array(plan.files.enumerated())) { index, file in
                try Task.checkCancellation()
                try await s3.download(connectionID: connectionID, bucket: bucket, key: file.key,
                                      to: DownloadPlan.url(of: file.path, in: root), memberID: memberID) {
                    tally.advance(index, to: $0)
                }
                tally.finish(index)
            }
            progress(TransferProgress(fraction: 1, detail: nil))
        } catch {
            try? fileManager.removeItem(at: root)
            throw error
        }
    }
}
