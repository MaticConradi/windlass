//
//  ListingCacheTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

struct ListingCacheTests {
    private func location(_ prefix: String) -> S3Location {
        S3Location(connectionID: UUID(), bucket: "b", prefix: prefix)
    }

    private func listing(_ name: String) -> S3Listing {
        S3Listing(items: [S3Item(kind: .object, name: name, key: name, bucket: "b")], notice: nil)
    }

    @Test func storesAndReturnsAListing() {
        let cache = ListingCache()
        let loc = location("a/")
        #expect(cache.listing(for: loc) == nil)
        cache.store(listing("x"), for: loc)
        #expect(cache.listing(for: loc)?.items.first?.name == "x")
    }

    @Test func invalidateDropsOneEntry() {
        let cache = ListingCache()
        let loc = location("a/")
        cache.store(listing("x"), for: loc)
        cache.invalidate(for: loc)
        #expect(cache.listing(for: loc) == nil)
    }

    @Test func invalidateAllDropsEverything() {
        let cache = ListingCache()
        let a = location("a/"), b = location("b/")
        cache.store(listing("x"), for: a)
        cache.store(listing("y"), for: b)
        cache.invalidateAll()
        #expect(cache.listing(for: a) == nil)
        #expect(cache.listing(for: b) == nil)
    }

    @Test func everyInvalidationBumpsTheGeneration() {
        // `S3Service.list` won't cache a listing whose fetch overlapped a bump, since it may
        // predate the write that caused it.
        let cache = ListingCache()
        let start = cache.generation

        cache.invalidate(for: location("a/"))
        #expect(cache.generation == start + 1)
        cache.invalidateAll()
        #expect(cache.generation == start + 2)
    }

    @Test func storingAndReadingLeaveTheGenerationAlone() {
        let cache = ListingCache()
        let loc = location("a/")

        cache.store(listing("x"), for: loc)
        _ = cache.listing(for: loc)

        #expect(cache.generation == 0)
    }

    @Test func evictsLeastRecentlyUsedBeyondTheLimit() {
        let cache = ListingCache(limit: 2)
        let a = location("a/"), b = location("b/"), c = location("c/")
        cache.store(listing("a"), for: a)
        cache.store(listing("b"), for: b)
        // Touch `a` so `b` becomes least-recently-used before the next store overflows.
        _ = cache.listing(for: a)
        cache.store(listing("c"), for: c)
        #expect(cache.listing(for: a) != nil)
        #expect(cache.listing(for: b) == nil)
        #expect(cache.listing(for: c) != nil)
    }

    @Test func reStoringDoesNotGrowTheEvictionOrder() {
        let cache = ListingCache(limit: 2)
        let a = location("a/"), b = location("b/")
        cache.store(listing("a1"), for: a)
        cache.store(listing("a2"), for: a)   // overwrite, not a new entry
        cache.store(listing("b"), for: b)
        // `a` was overwritten (not duplicated), so both entries still fit under the limit.
        #expect(cache.listing(for: a)?.items.first?.name == "a2")
        #expect(cache.listing(for: b) != nil)
    }
}
