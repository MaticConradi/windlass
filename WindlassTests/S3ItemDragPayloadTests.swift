//
//  S3ItemDragPayloadTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

struct S3ItemDragPayloadTests {

    static let connection = UUID()

    static func payload(items: [S3Item], sourcePrefix: String = "trips/",
                        connectionID: UUID = connection, bucket: String = "photos",
                        memberID: UUID? = nil) -> S3ItemDragPayload {
        S3ItemDragPayload(connectionID: connectionID, bucket: bucket, memberID: memberID,
                          sourcePrefix: sourcePrefix, items: items)
    }

    static func object(_ name: String) -> S3Item {
        S3Item(kind: .object, name: name, key: "trips/" + name, bucket: "photos")
    }

    // MARK: Round-trip

    @Test func survivesEncodingWithEveryFieldIntact() throws {
        let original = Self.payload(items: [Self.object("a.jpg"), Self.object("b.jpg")])
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(S3ItemDragPayload.self, from: data)

        #expect(decoded.connectionID == original.connectionID)
        #expect(decoded.bucket == "photos")
        #expect(decoded.sourcePrefix == "trips/")
        #expect(decoded.items.count == 2)
        #expect(decoded.s3Items.map(\.key) == ["trips/a.jpg", "trips/b.jpg"])
    }

    @Test func anObjectsSizeSurvivesTheDrag() throws {
        // A copy started from the drop budgets its temp space by size.
        let object = S3Item(kind: .object, name: "big.mov", key: "trips/big.mov", bucket: "photos",
                            size: 7_000_000_000)
        let data = try JSONEncoder().encode(Self.payload(items: [object]))
        let decoded = try JSONDecoder().decode(S3ItemDragPayload.self, from: data)

        #expect(decoded.s3Items.first?.size == 7_000_000_000)
    }

    @Test func anObjectsStorageClassSurvivesTheDrag() throws {
        // A copy or move started from the drop keeps the object in its class.
        let object = S3Item(kind: .object, name: "old.mov", key: "trips/old.mov", bucket: "photos",
                            storageClass: "GLACIER_IR")
        let data = try JSONEncoder().encode(Self.payload(items: [object]))
        let decoded = try JSONDecoder().decode(S3ItemDragPayload.self, from: data)

        #expect(decoded.s3Items.first?.storageClass == "GLACIER_IR")
    }

    @Test func rebuiltItemsCarryTheBucketAndMember() {
        let member = UUID()
        let rebuilt = Self.payload(items: [Self.object("a.jpg")], memberID: member).s3Items
        #expect(rebuilt.first?.bucket == "photos")
        #expect(rebuilt.first?.memberID == member)
    }

    @Test func sourceLocationReportsWhereTheDragStarted() {
        let location = Self.payload(items: [Self.object("a.jpg")]).sourceLocation
        #expect(location.bucket == "photos")
        #expect(location.prefix == "trips/")
    }

    @Test func aBucketRootDragHasNoBucketInItsSourceLocation() {
        // At the buckets root there is no bucket, and the empty string must not be mistaken
        // for one — `S3Location.bucket == nil` is what marks the buckets root.
        let payload = Self.payload(items: [], sourcePrefix: "", bucket: "")
        #expect(payload.sourceLocation.bucket == nil)
    }

    // MARK: Union across providers

    @Test func mergesTheProvidersOfAMultiRowDrag() {
        // A multi-row drag can deliver one provider per selected row; taking the first would
        // silently drop the rest of the selection.
        let merged = S3ItemDragPayload.union(of: [
            Self.payload(items: [Self.object("a.jpg")]),
            Self.payload(items: [Self.object("b.jpg")]),
            Self.payload(items: [Self.object("c.jpg")])
        ])
        #expect(merged?.items.count == 3)
        #expect(merged?.s3Items.map(\.name) == ["a.jpg", "b.jpg", "c.jpg"])
    }

    @Test func dedupesRepeatedItems() {
        // Each row may carry the *whole* selection, so the same key arrives many times.
        let selection = [Self.object("a.jpg"), Self.object("b.jpg")]
        let merged = S3ItemDragPayload.union(of: [
            Self.payload(items: selection),
            Self.payload(items: selection)
        ])
        #expect(merged?.items.count == 2)
    }

    @Test func keepsEveryBucketOfAMultiBucketDrag() {
        // Bucket rows all have the key "", so they must not be told apart by key.
        let buckets = ["photos", "videos"].map { S3Item(kind: .bucket, name: $0, key: "", bucket: $0) }
        let merged = S3ItemDragPayload.union(of: [
            Self.payload(items: buckets, sourcePrefix: "", bucket: ""),
            Self.payload(items: buckets, sourcePrefix: "", bucket: "")
        ])
        #expect(merged?.s3Items.map(\.name) == ["photos", "videos"])
    }

    @Test func keepsTheSourceContextOfTheMergedPayloads() {
        let merged = S3ItemDragPayload.union(of: [Self.payload(items: [Self.object("a.jpg")])])
        #expect(merged?.sourcePrefix == "trips/")
        #expect(merged?.connectionID == Self.connection)
    }

    @Test func refusesToMergePayloadsFromDifferentSources() {
        // Merging across sources would build a transfer that reads from the wrong bucket.
        let merged = S3ItemDragPayload.union(of: [
            Self.payload(items: [Self.object("a.jpg")]),
            Self.payload(items: [Self.object("b.jpg")], bucket: "other")
        ])
        #expect(merged?.items.count == 1)
        #expect(merged?.bucket == "photos")
    }

    @Test func isNilWhenThereIsNothingToMerge() {
        #expect(S3ItemDragPayload.union(of: []) == nil)
        #expect(S3ItemDragPayload.union(of: [Self.payload(items: [])]) == nil)
    }
}
