//
//  DropRouter.swift
//  Windlass
//

import AppKit
import Foundation

/// Decides what a drag of S3 items onto a destination means, and runs it.
///
/// The decision half is pure and `nonisolated` so it can be exercised directly in tests and
/// called from `dropUpdated` on every mouse move to keep the cursor badge honest. The
/// execution half dispatches into `TransferCoordinator`, which already owns expansion,
/// conflict prompts, progress, and post-transfer refresh — nothing new is built here.
///
/// Semantics follow Finder: staying on one connection relocates, crossing to another copies
/// (the source account is left intact), and ⌥/⌘ override either way.
/// `nonisolated` so the decision half — and `Operation`'s `Equatable` conformance — stay
/// usable off the main actor; only `perform` needs it.
nonisolated enum DropRouter {
    enum Operation: Equatable, Sendable {
        case copy
        case move
    }

    // MARK: Decision

    /// The operation a drop would perform, or `nil` if it isn't allowed.
    static func operation(
        for payload: S3ItemDragPayload,
        to destination: S3Location,
        modifiers: NSEvent.ModifierFlags = []
    ) -> Operation? {
        guard isAllowed(payload, to: destination) else { return nil }
        if modifiers.contains(.option) { return .copy }
        if modifiers.contains(.command) { return .move }
        // Same connection is a relocation; a different one is a migration that keeps the
        // original, since deleting from another provider's account on a stray drag is not
        // something to do by default.
        return payload.connectionID == destination.connectionID ? .move : .copy
    }

    /// Whether the items can land on the destination at all (see `S3Location.canReceive`).
    static func isAllowed(_ payload: S3ItemDragPayload, to destination: S3Location) -> Bool {
        destination.canReceive(payload.s3Items, from: payload.sourceLocation)
    }

    // MARK: Execution

    /// Runs the drop. Returns `false` if it wasn't allowed, so callers can report the drop
    /// as rejected rather than silently swallowing it.
    /// - Parameters:
    ///   - payload: The dragged items.
    ///   - destination: Where they were dropped.
    ///   - operation: Whether to copy or move them.
    ///   - transfers: The coordinator that runs the transfer.
    ///   - window: The browser window dropped into, where any prompt is asked.
    @MainActor
    @discardableResult
    static func perform(
        _ payload: S3ItemDragPayload,
        to destination: S3Location,
        operation: Operation,
        transfers: TransferCoordinator,
        window: UUID
    ) -> Bool {
        guard isAllowed(payload, to: destination) else { return false }
        transfers.transfer(payload.s3Items, from: payload.sourceLocation, to: destination,
                           move: operation == .move, window: window)
        return true
    }
}
