//
//  DestinationListing.swift
//  Windlass
//

import Foundation
import Observation

/// The load state for one level of a destination picker (buckets or the folders under a
/// prefix): the items, whether a load is in flight, and the last error.
///
/// A single generation-guarded `load` supersedes stale loads — navigation taps start
/// independent loads, so a slower earlier listing can return after a faster later one, and
/// only the newest is allowed to publish. The newest load always clears `isLoading`, even
/// when it is cancelled, so a cancelled final load can't strand the spinner.
@Observable
final class DestinationListing {
    private(set) var items: [S3Item] = []
    private(set) var isLoading = false
    /// Non-nil when the last load failed, so the UI can distinguish a real error from a
    /// genuinely empty level.
    private(set) var loadError: String?

    /// Incremented by each `load`; only the newest generation publishes its result.
    private var generation = 0

    /// Runs `fetch` as the newest load, publishing its items or an error message and clearing
    /// `isLoading` once complete. A load superseded by a newer one publishes nothing, leaving
    /// the state to that newer load.
    /// - Parameter fetch: Lists the current level's items.
    func load(_ fetch: () async throws -> [S3Item]) async {
        generation += 1
        let generation = self.generation
        isLoading = true
        loadError = nil
        let result: Result<[S3Item], any Error>
        do {
            result = .success(try await fetch())
        } catch {
            result = .failure(error)
        }
        // Superseded by a newer load, which owns the state.
        guard generation == self.generation else { return }
        isLoading = false
        switch result {
        case .success(let items):
            self.items = items
        case .failure(let error) where !(error is CancellationError):
            items = []
            loadError = S3Error.message(for: error)
        case .failure:
            break // Cancelled rather than failed: just the spinner clears.
        }
    }
}
