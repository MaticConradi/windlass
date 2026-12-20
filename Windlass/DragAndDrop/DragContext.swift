//
//  DragContext.swift
//  Windlass
//

import AppKit
import Observation

/// The in-app drag currently in flight, published the moment a drag starts.
///
/// `DropDelegate`'s `validateDrop`/`dropUpdated` are synchronous, but reading a payload out of
/// an `NSItemProvider` is not — so a drop target has no way to ask "would this be a move, a
/// copy, or forbidden?" while the cursor is over it. Since every `.s3ItemDrag` drag originates
/// in this app, the source records the payload here at drag start and every target reads it
/// synchronously to keep its badge and highlight honest.
///
/// A stale payload is harmless: it is only consulted for drags that advertise `.s3ItemDrag`,
/// and any new in-app drag overwrites it before the first `dropUpdated` arrives. `performDrop`
/// still decodes from the providers, which stays authoritative.
@Observable
final class DragContext {
    /// How long after opening a target another one may open. Spring-loading a folder swaps
    /// the rows out from under the cursor, so without a pause a drag held still could walk
    /// itself down the tree one folder at a time.
    private static let springLoadCooldown = Duration.milliseconds(900)

    /// The payload being dragged, or `nil` if no in-app drag has started this session.
    var payload: S3ItemDragPayload?

    /// Where a drop reads what was dragged: the system drag pasteboard, which holds the dragged
    /// items while `performDrop` runs. Only a test supplies another, standing in for a drag.
    let pasteboard: NSPasteboard

    private var lastSpringLoad: ContinuousClock.Instant?

    init(pasteboard: NSPasteboard = NSPasteboard(name: .drag)) {
        self.pasteboard = pasteboard
    }

    func begin(_ payload: S3ItemDragPayload) {
        self.payload = payload
        lastSpringLoad = nil
    }

    func end() {
        payload = nil
        lastSpringLoad = nil
    }

    /// Whether a target may arm its dwell timer right now.
    var canSpringLoad: Bool {
        guard let lastSpringLoad else { return true }
        return ContinuousClock.now - lastSpringLoad >= Self.springLoadCooldown
    }

    func didSpringLoad() {
        lastSpringLoad = ContinuousClock.now
    }
}
