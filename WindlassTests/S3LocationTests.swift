//
//  S3LocationTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

/// `contains` decides which finished operations refresh the browser, so a miss leaves a stale
/// listing on screen and a false hit reloads one that didn't change.
struct S3LocationTests {
    private static let connection = UUID()

    private static func location(bucket: String? = "photos", prefix: String = "",
                                 memberID: UUID? = nil, connectionID: UUID = connection) -> S3Location {
        S3Location(connectionID: connectionID, bucket: bucket, prefix: prefix, memberID: memberID)
    }

    @Test func aLocationContainsItselfAndEverythingBeneathIt() {
        let trips = Self.location(prefix: "trips/")

        #expect(trips.contains(trips))
        #expect(trips.contains(Self.location(prefix: "trips/2026/july/")))
    }

    @Test func aLocationDoesNotContainItsParentOrASibling() {
        let trips = Self.location(prefix: "trips/")

        #expect(!trips.contains(Self.location()))
        #expect(!trips.contains(Self.location(prefix: "work/")))
    }

    @Test func aSiblingSharingTheNamePrefixIsNotContained() {
        // "trips-old/" starts with "trips" as a string, but not with the prefix "trips/".
        #expect(!Self.location(prefix: "trips/").contains(Self.location(prefix: "trips-old/")))
    }

    @Test func anotherBucketMemberOrConnectionIsNotContained() {
        let bucketRoot = Self.location()

        #expect(!bucketRoot.contains(Self.location(bucket: "archive")))
        #expect(!bucketRoot.contains(Self.location(memberID: UUID())))
        #expect(!bucketRoot.contains(Self.location(connectionID: UUID())))
    }

    @Test func theBucketsRootContainsItsWholeConnection() {
        let bucketsRoot = Self.location(bucket: nil)

        #expect(bucketsRoot.contains(Self.location(prefix: "a/", memberID: UUID())))
        #expect(!bucketsRoot.contains(Self.location(connectionID: UUID())))
    }

    // MARK: contents(of:)

    @Test func aFolderRowLeadsToItsPrefixInTheSameBucket() {
        let row = S3Item(kind: .folder, name: "2026", key: "trips/2026/", bucket: "photos")

        #expect(Self.location(prefix: "trips/").contents(of: row) == Self.location(prefix: "trips/2026/"))
    }

    @Test func aBucketRowLeadsToItsRootOnTheRowsMember() {
        // At an aggregate's bucket list each row carries the member it was listed from.
        let member = UUID()
        let row = S3Item(kind: .bucket, name: "photos", key: "", bucket: "photos", memberID: member)

        #expect(Self.location(bucket: nil).contents(of: row) == Self.location(memberID: member))
    }

    @Test func anObjectHasNoContents() {
        #expect(Self.location(prefix: "trips/2026/").contents(of: Fixtures.object) == nil)
    }

    // Going up selects the parent's row whose contents are the location just left, so that
    // row has to lead straight back.
    @Test func theParentsRowForALocationLeadsBackToIt() {
        let folder = Self.location(prefix: "trips/2026/")
        let folderRow = S3Item(kind: .folder, name: "2026", key: "trips/2026/", bucket: "photos")
        #expect(folder.parent?.contents(of: folderRow) == folder)

        let member = UUID()
        let bucketRoot = Self.location(memberID: member)
        let bucketRow = S3Item(kind: .bucket, name: "photos", key: "", bucket: "photos", memberID: member)
        #expect(bucketRoot.parent?.contents(of: bucketRow) == bucketRoot)
    }

    // MARK: Receiving items

    // A picker offers "Move Here" wherever the user browses, so the location itself has to know
    // where items can't go: a move there would copy each item onto itself, then delete it.
    @Test func itemsCannotBeSentWhereTheyAlreadyAre() {
        let trips = Self.location(prefix: "trips/")
        let photo = S3Item(kind: .object, name: "a.jpg", key: "trips/a.jpg", bucket: "photos")

        #expect(!trips.canReceive([photo], from: trips))
        #expect(Self.location(prefix: "archive/").canReceive([photo], from: trips))
        #expect(Self.location(prefix: "trips/", connectionID: UUID()).canReceive([photo], from: trips))
    }

    @Test func aFolderCannotBeSentIntoItself() {
        let trips = Self.location(prefix: "trips/")
        let folder = S3Item(kind: .folder, name: "2026", key: "trips/2026/", bucket: "photos")

        #expect(!Self.location(prefix: "trips/2026/").canReceive([folder], from: trips))
        #expect(!Self.location(prefix: "trips/2026/july/").canReceive([folder], from: trips))
        #expect(Self.location(prefix: "trips/2026-old/").canReceive([folder], from: trips))
    }

    @Test func aBucketCannotBePouredIntoItself() {
        let root = Self.location(bucket: nil)
        let bucket = S3Item(kind: .bucket, name: "photos", key: "", bucket: "photos")

        #expect(!Self.location(prefix: "backup/").canReceive([bucket], from: root))
        #expect(Self.location(bucket: "archive").canReceive([bucket], from: root))
    }

    // MARK: Showing a location

    @Test func aPathNamesTheBucketAndEachFolder() {
        #expect(Self.location(prefix: "trips/2026/").displayPath == "photos › trips › 2026")
        #expect(Self.location().displayPath == "photos")
        #expect(Self.location(bucket: nil).displayPath.isEmpty)
    }
}
