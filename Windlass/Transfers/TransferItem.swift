//
//  TransferItem.swift
//  Windlass
//

import Foundation

nonisolated enum TransferDirection: Sendable {
    case download
    case upload
    case delete
    case copy
    case move
    case rename
}

nonisolated enum TransferState: Sendable, Equatable {
    case queued
    case checking
    case running(Double)
    case completed
    case failed(String)
    case cancelled
}

/// Progress update from a running transfer: a fraction plus an optional human
/// detail (e.g. the current file within a folder upload).
nonisolated struct TransferProgress: Sendable {
    var fraction: Double
    var detail: String?
}

/// One transfer's identity, local file, and current state, as shown in the transfers list.
nonisolated struct TransferItem: Identifiable, Sendable {
    let id: UUID
    let direction: TransferDirection
    let fileName: String
    let bucket: String
    let key: String
    /// The file or folder on this Mac the transfer writes or reads — a download's destination,
    /// an upload's source — or `nil` for operations that stay on the server.
    let localURL: URL?
    var state: TransferState
    /// Sub-line shown under the progress bar (current file, counts, …).
    var detail: String?

    init(
        id: UUID,
        direction: TransferDirection,
        fileName: String,
        bucket: String,
        key: String,
        localURL: URL? = nil,
        state: TransferState,
        detail: String? = nil
    ) {
        self.id = id
        self.direction = direction
        self.fileName = fileName
        self.bucket = bucket
        self.key = key
        self.localURL = localURL
        self.state = state
        self.detail = detail
    }

    var isFinished: Bool {
        switch state {
        case .completed, .failed, .cancelled: true
        case .queued, .checking, .running: false
        }
    }
}

/// Errors surfaced by a transfer that couldn't do what the user asked without losing data, or
/// that completed its main work but not a follow-up step.
nonisolated enum TransferError: Error, LocalizedError {
    /// A cross-connection move copied everything but failed to delete `count` sources,
    /// so those objects remain at the origin (the move degraded to a copy for them).
    case moveSourcesNotDeleted(count: Int)
    /// More than one item of a copy or upload would be written to `key` — say, two buckets
    /// poured into one folder that both hold it — so whichever landed last would silently
    /// replace the others. Nothing was transferred.
    case destinationCollision(key: String)
    /// A move within a bucket stopped partway — for `reason` — after it may have replaced
    /// objects that were themselves being moved. Their originals were kept, under the temporary
    /// keys in `kept`, rather than deleted with the move's other temporary copies.
    case moveInterrupted(reason: String, kept: [String])

    var errorDescription: String? {
        switch self {
        case .moveSourcesNotDeleted(let count):
            return "Copied successfully, but \(count) source item\(Formatters.plural(count)) couldn't be deleted and remain at the origin."
        case .destinationCollision(let key):
            return "More than one of the items would be written to “\(key)”, so nothing was transferred. Send them to separate folders."
        case .moveInterrupted(let reason, let kept):
            let names = kept.prefix(3).map { "“\($0)”" }.joined(separator: ", ")
            let more = kept.count > 3 ? " and \(kept.count - 3) more" : ""
            return "\(reason) The move stopped partway, so the originals of objects it may already have replaced are kept under temporary names: \(names)\(more)."
        }
    }
}

/// How to resolve an upload, copy, or move that would overwrite existing objects.
nonisolated enum ConflictResolution: Sendable {
    case replaceConflicts
    case skipConflicts
    case cancel
}

/// Prompt data when an upload, copy, or move would overwrite existing objects.
nonisolated struct ConflictRequest: Identifiable, Sendable {
    let id: UUID
    let conflictCount: Int
    let totalCount: Int
    /// The browser window the operation was started from: the prompt is shown there.
    let windowID: UUID
}
