//
//  KeyListingTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

struct KeyListingTests {
    @Test func aCompleteListingHandsBackItsKeys() throws {
        let listing = KeyListing(keys: ["a.txt", "b.txt"], isComplete: true)

        #expect(try listing.requireComplete(for: "delete “docs”") == ["a.txt", "b.txt"])
    }

    @Test func aPartialListingRefusesToAnswer() {
        let listing = KeyListing(keys: ["a.txt"], isComplete: false)

        // Acting on a partial subtree is the data-loss path: a move would delete
        // sources it never copied, and a delete would report success while leaving
        // objects behind.
        #expect(throws: S3Error.self) {
            try listing.requireComplete(for: "delete “docs”")
        }
    }

    @Test func theRefusalNamesTheOperationAndSaysNothingChanged() throws {
        let listing = KeyListing(keys: [], isComplete: false)

        do {
            _ = try listing.requireComplete(for: "move “photos”")
            Issue.record("expected a partial listing to throw")
        } catch {
            let message = S3Error.message(for: error)
            #expect(message.contains("move “photos”"))
            #expect(message.contains("nothing was changed"))
        }
    }

    @Test func anEmptyCompleteListingIsStillUsable() throws {
        // An empty folder is a real, complete answer — distinct from a truncated one.
        let listing = KeyListing(keys: [], isComplete: true)

        #expect(try listing.requireComplete(for: "delete “empty”").isEmpty)
    }
}
