//
//  RetainedSession.swift
//  Windlass
//

import Foundation

/// A single held reference to a pooled `S3Service` session.
///
/// Swapping to a different connection retains the new session before releasing the old one,
/// so re-selecting the same connection never lets its refcount reach zero (which would shut
/// down and rebuild its client, and could tear it out from under a running transfer). Used
/// by the browser and the copy-destination picker, which each keep exactly one session open.
///
/// Calls can overlap — a second selection starts its swap while the first is still retaining —
/// so only the latest `swap` or `release` decides what is held. A swap overtaken by a newer
/// call releases whatever it retained and throws `CancellationError`.
final class RetainedSession {
    private let s3: S3Service
    /// The connection currently held, or `nil` when none is.
    private(set) var connectionID: UUID?
    /// Bumped by every `swap` and `release`, so a swap resuming after a newer call can tell it
    /// has been overtaken.
    private var generation = 0

    init(s3: S3Service) {
        self.s3 = s3
    }

    /// Retains `connection`'s session and releases whichever was held before — retaining
    /// first, so swapping to the same connection nets back to the same refcount rather than
    /// dropping to zero.
    /// - Parameters:
    ///   - connection: The connection to open.
    ///   - credentials: The secret for a standard connection; `nil` for an aggregate.
    ///   - memberCredentials: Each aggregate member's secret, keyed by member id.
    /// - Throws: `CancellationError` when a newer `swap` or `release` overtook this one, which
    ///   then leaves the held session to that call. Otherwise the error from
    ///   `S3Service.retain`, after releasing the previously held session and clearing
    ///   `connectionID`.
    func swap(to connection: Connection, credentials: Credentials?,
              memberCredentials: [UUID: Credentials] = [:]) async throws {
        generation += 1
        let generation = self.generation
        let retained: UUID
        do {
            retained = try await s3.retain(connection, credentials: credentials,
                                           memberCredentials: memberCredentials)
        } catch {
            guard generation == self.generation else { throw CancellationError() }
            await release()
            throw error
        }
        guard generation == self.generation else {
            await s3.release(retained)
            throw CancellationError()
        }
        let previous = connectionID
        connectionID = retained
        if let previous { await s3.release(previous) }
    }

    /// Releases the held session, if any, and overtakes any swap still in flight.
    func release() async {
        generation += 1
        let previous = connectionID
        connectionID = nil
        if let previous { await s3.release(previous) }
    }
}
