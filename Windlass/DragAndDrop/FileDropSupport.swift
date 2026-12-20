//
//  FileDropSupport.swift
//  Windlass
//

import AppKit
import UniformTypeIdentifiers

/// The one place that says what a drop target accepts and how a Finder drag becomes URLs.
///
/// Split out of `SpringLoadedDropDelegate` because the delegate is a SwiftUI value that can
/// only be exercised through a live drag session — while the decisions below are pure, and
/// are the part that actually goes wrong.
nonisolated enum FileDropSupport {
    /// Registered by every target that takes both in-app items and Finder files.
    static let acceptedTypes: [UTType] = [.s3ItemDrag, .fileURL]
    /// Registered by a target that routes in-app items only (a sidebar connection, which
    /// has no bucket of its own to upload into).
    static let inAppOnlyTypes: [UTType] = [.s3ItemDrag]

    // MARK: Decision

    /// Whether a drop should be handled as a Finder file upload.
    ///
    /// An in-app drag also advertises the Finder file promise it carries, so it must be
    /// judged as an in-app drop or not at all — otherwise an item that *can't* land here
    /// would be rescued by the upload path and round-trip through a download.
    /// - Parameters:
    ///   - hasInAppItems: Whether the drag carries an in-app payload.
    ///   - hasFileURLs: Whether the drag carries file URLs.
    ///   - acceptsFiles: Whether this target uploads Finder files at all.
    ///   - destinationBucket: The target's bucket; `nil` for a target that isn't a
    ///     destination on its own.
    /// - Returns: `true` when the drop should upload.
    static func acceptsFileDrop(hasInAppItems: Bool, hasFileURLs: Bool,
                                acceptsFiles: Bool, destinationBucket: String?) -> Bool {
        guard !hasInAppItems, acceptsFiles, destinationBucket != nil else { return false }
        return hasFileURLs
    }

    /// The dropped URLs that may be uploaded: everything except our own scratch exports.
    ///
    /// Compared by resolved path *components* rather than `hasPrefix` on a string — the
    /// scratch root carries no trailing separator, so a sibling directory whose name merely
    /// starts with the same text would otherwise be swallowed. Both sides are resolved, so
    /// a temporary directory reached through a symlink still matches.
    /// - Parameters:
    ///   - urls: The dropped URLs.
    ///   - scratchRoot: The directory holding this session's drag exports.
    /// - Returns: The URLs that aren't inside `scratchRoot`.
    static func uploadableURLs(from urls: [URL], scratchRoot: URL) -> [URL] {
        let root = scratchRoot.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return urls.filter { url in
            let components = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            guard components.count >= root.count else { return true }
            return Array(components.prefix(root.count)) != root
        }
    }

    // MARK: Pasteboard

    /// The file URLs on `pasteboard`, materialized through `NSURL` — which is what consumes
    /// the sandbox-extension token Finder attaches to the `public.file-url` flavor and gets
    /// the extension issued to this process. Reading the path as a string instead would
    /// hand back something we can't open.
    ///
    /// Parameterized on the pasteboard purely so tests can drive it with a private one.
    /// - Parameter pasteboard: The pasteboard to read.
    /// - Returns: Its file URLs, empty when it carries none.
    static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return (pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL]) ?? []
    }

    /// The in-app items on `pasteboard`, merged across its items, or `nil` when it carries none —
    /// a Finder drag, say.
    ///
    /// Read straight off the pasteboard, synchronously, rather than through
    /// `DropInfo.itemProviders(for:)`. A row's drag also carries a file promise, and asking SwiftUI
    /// for providers *receives every promise on the pasteboard*: each dragged object — or a whole
    /// bucket — would be downloaded to a scratch folder just to read the payload beside it.
    ///
    /// The type is matched ignoring case: SwiftUI writes it under a lowercased identifier,
    /// while pasteboard types are compared exactly.
    /// - Parameter pasteboard: The drag pasteboard, read during `performDrop`.
    /// - Returns: The dragged items, or `nil` when there are none of ours.
    static func inAppPayload(from pasteboard: NSPasteboard) -> S3ItemDragPayload? {
        let identifier = UTType.s3ItemDrag.identifier.lowercased()
        var payloads: [S3ItemDragPayload] = []
        for item in pasteboard.pasteboardItems ?? [] {
            guard let type = item.types.first(where: { $0.rawValue.lowercased() == identifier }),
                  let data = item.data(forType: type),
                  let payload = try? JSONDecoder().decode(S3ItemDragPayload.self, from: data)
            else { continue }
            payloads.append(payload)
        }
        // A multi-row drag carries the whole selection on every row, so merge rather than take
        // the first.
        return S3ItemDragPayload.union(of: payloads)
    }

    /// The items an in-app drop may act on: only those that the drag this app started and the
    /// drag pasteboard agree on.
    ///
    /// The system drag pasteboard is where AppKit drags — this app's own included — put their
    /// items, but it isn't every drag's: a drag from a Dock stack has a pasteboard of its own and
    /// leaves there whatever an earlier drag did. Trusting it alone once turned a folder dragged
    /// in from the Dock into a *move* of a folder dragged out to Finder minutes before. So a drop
    /// is only taken as in-app when the drag itself says so (`DropInfo` reads the drag's own
    /// pasteboard), and then only for items both sources name. Anything else does nothing.
    /// - Parameters:
    ///   - started: What this app's last drag started with (`DragContext.payload`).
    ///   - onDragPasteboard: What the system drag pasteboard holds now.
    /// - Returns: The items to act on, or `nil` when the two disagree or either is missing.
    static func confirmedInAppPayload(started: S3ItemDragPayload?,
                                      onDragPasteboard: S3ItemDragPayload?) -> S3ItemDragPayload? {
        guard let started, let onDragPasteboard, started == onDragPasteboard else { return nil }
        return started
    }

    // MARK: Dropped files

    /// Starts loading a dropped file's URL, which must happen before `performDrop` returns — a
    /// drop's contents are readable only until then. The result may arrive later.
    /// - Parameter provider: A provider `DropInfo` handed back for `.fileURL`.
    /// - Returns: A task yielding the URL, or `nil` when it couldn't be read.
    static func startLoadingFileURL(_ provider: NSItemProvider) -> Task<URL?, Never> {
        let (stream, continuation) = AsyncStream.makeStream(of: URL?.self)
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            continuation.yield(url)
            continuation.finish()
        }
        return Task {
            for await url in stream { return url }
            return nil
        }
    }

    /// The URLs to upload for a file drop: what the drop's own providers say was dropped, each
    /// swapped for the same file's URL off the drag pasteboard where it has one.
    ///
    /// The providers decide *what* is uploaded, since only they are certainly this drag's. The
    /// drag pasteboard's URL is preferred for the same file because, read through `NSURL`, it
    /// carries the sandbox extension Finder attaches. A pasteboard URL for any other file is a
    /// leftover from an earlier drag and is ignored.
    /// - Parameters:
    ///   - dropped: The URLs the drop's providers loaded.
    ///   - pasteboard: The URLs on the drag pasteboard, read during `performDrop`.
    /// - Returns: One URL per dropped file.
    static func uploadURLs(dropped: [URL], pasteboard: [URL]) -> [URL] {
        func path(_ url: URL) -> String {
            ((url as NSURL).filePathURL ?? url).standardizedFileURL.resolvingSymlinksInPath().path
        }
        let byPath = Dictionary(pasteboard.map { (path($0), $0) }, uniquingKeysWith: { first, _ in first })
        return dropped.map { byPath[path($0)] ?? $0 }
    }
}
