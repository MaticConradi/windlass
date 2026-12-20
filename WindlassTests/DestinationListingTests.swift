//
//  DestinationListingTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

struct DestinationListingTests {

    @Test func publishesItemsAndClearsLoading() async {
        let listing = DestinationListing()
        await listing.load { [S3Item(kind: .folder, name: "d", key: "d/", bucket: "b")] }
        #expect(listing.items.count == 1)
        #expect(!listing.isLoading)
        #expect(listing.loadError == nil)
    }

    @Test func recordsAnErrorMessageOnFailure() async {
        struct Boom: Error {}
        let listing = DestinationListing()
        await listing.load { throw Boom() }
        #expect(listing.items.isEmpty)
        #expect(listing.loadError != nil)
        #expect(!listing.isLoading)
    }

    // Regression: a cancelled *final* load (no newer load to own the state) must clear the
    // spinner rather than strand `isLoading` at true.
    @Test func aCancelledFinalLoadClearsLoading() async {
        let listing = DestinationListing()
        await listing.load { throw CancellationError() }
        #expect(!listing.isLoading)
    }

    @Test func aFailedLoadClearsAnyPriorError() async {
        struct Boom: Error {}
        let listing = DestinationListing()
        await listing.load { throw Boom() }
        #expect(listing.loadError != nil)
        await listing.load { [S3Item(kind: .folder, name: "d", key: "d/", bucket: "b")] }
        #expect(listing.loadError == nil)
    }
}
