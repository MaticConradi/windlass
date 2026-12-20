//
//  ListingCache.swift
//  Windlass
//

import Foundation

/// A bounded, least-recently-used cache of folder listings keyed by location, so revisits
/// and Back/Forward navigation don't re-hit the API.
///
/// Not synchronized on its own: it is owned by an `S3Service` session and only ever touched
/// on that actor, which serializes all access. `nonisolated` so it lives inside the off-main
/// service rather than inheriting the project's default main-actor isolation.
nonisolated final class ListingCache {
    private var entries: [S3Location: S3Listing] = [:]
    /// Locations in least→most recently used order, driving eviction.
    private var order: [S3Location] = []
    /// The maximum number of listings retained before the least-recently-used are evicted.
    private let limit: Int
    /// Bumped by every invalidation. A listing fetched while this changed may predate the write
    /// behind the invalidation, so its caller shouldn't store it.
    private(set) var generation = 0

    /// Creates an empty cache.
    /// - Parameter limit: The maximum number of listings to retain.
    init(limit: Int = 256) {
        self.limit = limit
    }

    /// The cached listing for `location`, marked most-recently-used.
    /// - Parameter location: The browsed location.
    /// - Returns: The cached listing, or `nil` when none is stored.
    func listing(for location: S3Location) -> S3Listing? {
        guard let listing = entries[location] else { return nil }
        touch(location)
        return listing
    }

    /// Stores `listing` for `location` as most-recently-used, evicting the least-recently-used
    /// entries once the cache exceeds its limit.
    /// - Parameters:
    ///   - listing: The listing to cache.
    ///   - location: The location it was listed for.
    func store(_ listing: S3Listing, for location: S3Location) {
        let isNew = entries[location] == nil
        entries[location] = listing
        touch(location)
        guard isNew else { return }
        while order.count > limit {
            let evicted = order.removeFirst()
            entries[evicted] = nil
        }
    }

    /// Drops the cached listing for `location`, if any.
    /// - Parameter location: The location to evict.
    func invalidate(for location: S3Location) {
        entries[location] = nil
        order.removeAll { $0 == location }
        generation += 1
    }

    /// Drops every cached listing.
    func invalidateAll() {
        entries.removeAll()
        order.removeAll()
        generation += 1
    }

    private func touch(_ location: S3Location) {
        order.removeAll { $0 == location }
        order.append(location)
    }
}
