//
//  ScratchDownload.swift
//  Windlass
//

import Foundation

/// Runs work that materializes S3 objects into a temporary directory while holding the
/// connection's session open, for Quick Look previews. (Finder drag-export runs as a transfer
/// instead — see `TransferCoordinator.export`.)
nonisolated enum ScratchDownload {
    /// Holds `connectionID`'s session open, gives `body` a fresh scratch directory to write
    /// into, and releases the session afterward.
    ///
    /// The directory is left in place for the caller — QuickLook and Finder both read the
    /// files after this returns, so they can't be deleted inline; `TempScratch` reaps old
    /// directories on the next launch instead.
    /// - Parameters:
    ///   - connectionID: The connection whose already-open session to pin for the download.
    ///   - s3: The service owning the session pool.
    ///   - body: Runs against the fresh scratch directory and returns its result.
    /// - Returns: Whatever `body` returns.
    /// - Throws: `S3Error.notConnected` when the session isn't open, the file-system error when
    ///   the scratch directory can't be created, plus anything `body` throws.
    static func withScratchSession<T>(
        connectionID: UUID,
        s3: S3Service,
        _ body: (_ directory: URL) async throws -> T
    ) async throws -> T {
        // Pin the (already-open, browsed) session so a connection switch mid-download doesn't
        // shut its client. Non-fatal if it isn't open — the caller surfaces `.notConnected`.
        guard await s3.retainExisting(connectionID) else { throw S3Error.notConnected }
        defer { await s3.release(connectionID) }
        return try await body(TempScratch.newDirectory())
    }
}
