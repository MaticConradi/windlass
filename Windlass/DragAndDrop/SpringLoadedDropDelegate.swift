//
//  SpringLoadedDropDelegate.swift
//  Windlass
//

import AppKit
import os
import SwiftUI
import UniformTypeIdentifiers

/// Holds the dwell timer for one drop target.
///
/// A reference type because `DropDelegate` is a struct rebuilt on every render — a `Task`
/// stored in the delegate itself wouldn't survive to be cancelled on exit.
final class SpringLoader {
    /// How long the cursor must rest on a target before it opens. Matches Finder.
    static let dwell = Duration.milliseconds(600)

    private var task: Task<Void, Never>?

    func begin(_ action: @escaping () -> Void) {
        cancel()
        task = Task {
            try? await Task.sleep(for: Self.dwell)
            guard !Task.isCancelled else { return }
            action()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}

/// The drop behaviour shared by every target in the app: folder and bucket rows, breadcrumbs,
/// the table background, and sidebar connections.
///
/// `DropDelegate` rather than `.dropDestination` because only the delegate exposes
/// enter/exit (spring loading and highlighting), a live `DropProposal` (so the cursor shows
/// copy vs move as ⌥/⌘ are pressed), and a synchronous `performDrop` — the only moment the
/// drag pasteboard can be read, which is what lets the in-app payload be taken without
/// resolving the Finder file promise that object drags also carry.
struct SpringLoadedDropDelegate: DropDelegate {
    /// Where routed items land. `nil` for a target that isn't a destination on its own — a
    /// sidebar connection has no bucket until the user picks one.
    var destination: S3Location?
    /// Whether files dragged in from Finder upload here.
    var acceptsFiles: Bool = true
    let transfers: TransferCoordinator
    let dragContext: DragContext
    /// The browser window the target is in: a transfer the drop starts asks its questions there.
    let windowID: UUID
    let springLoader: SpringLoader
    @Binding var isTargeted: Bool
    /// Opens this target mid-drag after the dwell. `nil` disables spring loading.
    var springLoad: (() -> Void)?
    /// Takes over routing for targets that must ask the user first (a sidebar connection
    /// opens the destination picker). Returning `true` means handled.
    var handlePayload: ((S3ItemDragPayload) -> Bool)?

    /// The pasteboard the drop is read from (see `DragContext.pasteboard`).
    private var dragPasteboard: NSPasteboard { dragContext.pasteboard }

    // MARK: DropDelegate

    func validateDrop(info: DropInfo) -> Bool {
        operation(for: info) != nil || acceptsFileDrop(info)
    }

    func dropEntered(info: DropInfo) {
        guard validateDrop(info: info) else { return }
        isTargeted = true
        guard let springLoad, dragContext.canSpringLoad else { return }
        springLoader.begin {
            dragContext.didSpringLoad()
            springLoad()
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if let operation = operation(for: info) {
            return DropProposal(operation: operation == .move ? .move : .copy)
        }
        if acceptsFileDrop(info) { return DropProposal(operation: .copy) }
        return DropProposal(operation: .forbidden)
    }

    func dropExited(info: DropInfo) {
        reset()
    }

    func performDrop(info: DropInfo) -> Bool {
        reset()

        // What the drag carries is decided by `info` alone, which SwiftUI reads from the drag's
        // own pasteboard. The system drag pasteboard is only consulted to confirm or complete
        // that: a drag from elsewhere — a Dock stack — doesn't use it, and finds there whatever
        // an earlier drag left behind.
        if info.hasItemsConforming(to: [.s3ItemDrag]) {
            return dropInAppItems()
        }
        guard acceptsFiles, let destination, destination.bucket != nil else {
            Self.logger.notice("drop: this target doesn't take files")
            return false
        }
        let providers = info.itemProviders(for: [.fileURL])
        guard !providers.isEmpty else {
            Self.logger.notice("drop: nothing to upload — the drag carries no files")
            return false
        }
        // Both have to be read now: a drop's contents are only readable until this returns. The
        // providers' loads must start here even though they finish later.
        let loads = providers.map(FileDropSupport.startLoadingFileURL)
        let pasteboardURLs = FileDropSupport.fileURLs(from: dragPasteboard)
        let transfers = self.transfers
        let window = windowID
        Task { @MainActor in
            var dropped: [URL] = []
            for load in loads {
                if let url = await load.value { dropped.append(url) }
            }
            guard !dropped.isEmpty else {
                transfers.reportFailure(
                    "Couldn’t read the dropped \(Formatters.count(providers.count, "item")). Try dragging from Finder again, or use Upload.",
                    fileName: "Upload"
                )
                return
            }
            let urls = FileDropSupport.uploadURLs(dropped: dropped, pasteboard: pasteboardURLs)
            Self.logger.debug("file drop: \(urls.count) file(s), \(pasteboardURLs.count) pasteboard url(s)")
            Self.startUpload(urls, destination: destination, transfers: transfers, window: window)
        }
        return true
    }

    /// Drops the app's own items — only those both the drag this app started and the drag
    /// pasteboard name (see `FileDropSupport.confirmedInAppPayload`).
    ///
    /// Read straight off the drag pasteboard rather than through `DropInfo.itemProviders(for:)`,
    /// which would resolve the rows' file promises: downloading every dragged object just to read
    /// the payload beside it.
    private func dropInAppItems() -> Bool {
        let onPasteboard = FileDropSupport.inAppPayload(from: dragPasteboard)
        guard let payload = FileDropSupport.confirmedInAppPayload(started: dragContext.payload,
                                                                  onDragPasteboard: onPasteboard)
        else {
            Self.logger.error("item drop: couldn’t confirm which items were dragged, so nothing was done")
            return false
        }
        dragContext.end()
        return route(payload)
    }

    // MARK: Internals

    private func reset() {
        springLoader.cancel()
        isTargeted = false
    }

    /// The operation an in-app drop would perform right now, or `nil` if it can't be routed.
    /// Reads the live modifier flags so the badge tracks ⌥/⌘ as they're held.
    private func operation(for info: DropInfo) -> DropRouter.Operation? {
        guard info.hasItemsConforming(to: [.s3ItemDrag]), let payload = dragContext.payload else { return nil }
        // A target that defers to the user (the picker) can always accept; which of copy or
        // move happens is decided there, so show the neutral copy badge.
        if handlePayload != nil { return .copy }
        guard let destination else { return nil }
        return DropRouter.operation(for: payload, to: destination, modifiers: NSEvent.modifierFlags)
    }

    private func acceptsFileDrop(_ info: DropInfo) -> Bool {
        FileDropSupport.acceptsFileDrop(
            hasInAppItems: info.hasItemsConforming(to: [.s3ItemDrag]),
            hasFileURLs: info.hasItemsConforming(to: [.fileURL]),
            acceptsFiles: acceptsFiles,
            destinationBucket: destination?.bucket
        )
    }

    /// Sends dropped in-app items where this target sends them: to the user's choice for a
    /// target that asks first, otherwise straight to the destination.
    /// - Parameter payload: The dropped items.
    /// - Returns: Whether the drop did anything.
    private func route(_ payload: S3ItemDragPayload) -> Bool {
        if let handlePayload { return handlePayload(payload) }
        guard let destination,
              let operation = DropRouter.operation(for: payload, to: destination, modifiers: NSEvent.modifierFlags)
        else {
            // The drop isn't allowed here — already signalled by the forbidden cursor, so this
            // is logged rather than surfaced.
            Self.logger.notice("item drop: no routable operation for this destination")
            return false
        }
        return DropRouter.perform(payload, to: destination, operation: operation, transfers: transfers,
                                  window: windowID)
    }

    /// Enqueues an upload for URLs already in hand.
    ///
    /// `static` so the asynchronous fallback's `Task` captures only what it needs rather than
    /// the delegate, which holds a non-`Sendable` `Binding`.
    /// - Returns: Whether anything was enqueued.
    @MainActor
    @discardableResult
    private static func startUpload(_ urls: [URL], destination: S3Location,
                                    transfers: TransferCoordinator, window: UUID) -> Bool {
        // Belt and braces against a re-upload loop: an in-app drag has been caught above, but
        // never re-ingest our own drag export.
        let uploadable = FileDropSupport.uploadableURLs(from: urls, scratchRoot: TempScratch.root)
        guard !uploadable.isEmpty else {
            logger.notice("file drop: all \(urls.count) url(s) were our own scratch export; ignored")
            return false
        }
        transfers.uploadItems(uploadable, to: destination, window: window)
        return true
    }

    private nonisolated static let logger = Logger(category: "drops")
}
