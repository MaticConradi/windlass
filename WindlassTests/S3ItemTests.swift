//
//  S3ItemTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

struct S3ItemTests {

    // Keys/buckets containing the old "|" delimiter must not alias two
    // distinct items to the same id.
    @Test func idsAreDistinctForDelimiterContainingKeys() {
        let a = S3Item(kind: .object, name: "x", key: "a|b", bucket: "bucket")
        let b = S3Item(kind: .object, name: "x", key: "a", bucket: "b|bucket")
        #expect(a.id != b.id)
    }

    @Test func idIsStableForSameItem() {
        let a = S3Item(kind: .folder, name: "docs", key: "docs/", bucket: "bucket")
        let b = S3Item(kind: .folder, name: "docs", key: "docs/", bucket: "bucket")
        #expect(a.id == b.id)
    }

    @Test func memberIdChangesIdentity() {
        let member = UUID()
        let a = S3Item(kind: .object, name: "x", key: "k", bucket: "bucket", memberID: member)
        let b = S3Item(kind: .object, name: "x", key: "k", bucket: "bucket", memberID: nil)
        #expect(a.id != b.id)
    }

    // MARK: s3URI

    @Test func s3URIOfABucketIsJustItsName() {
        #expect(Fixtures.bucket.s3URI == "s3://photos")
    }

    @Test func s3URIOfAnObjectCombinesBucketAndKey() {
        #expect(Fixtures.object.s3URI == "s3://photos/trips/2026/sunset.jpg")
    }

    @Test func s3URIOfAFolderKeepsTheTrailingDelimiter() {
        #expect(Fixtures.folder.s3URI == "s3://photos/trips/2026/")
    }

    @Test func s3URITreatsAMissingBucketAsEmpty() {
        let orphan = S3Item(kind: .object, name: "x", key: "k", bucket: nil)
        #expect(orphan.s3URI == "s3:///k")
    }

    // MARK: typeDescription

    @Test func typeDescriptionNamesBucketsAndFolders() {
        #expect(S3Item(kind: .bucket, name: "photos", key: "", bucket: nil).typeDescription == "Bucket")
        #expect(S3Item(kind: .folder, name: "docs", key: "docs/", bucket: "b").typeDescription == "Folder")
    }

    @Test func typeDescriptionUsesTheUppercasedExtensionForObjects() {
        #expect(S3Item(kind: .object, name: "photo.PNG", key: "photo.PNG", bucket: "b").typeDescription == "PNG file")
        #expect(S3Item(kind: .object, name: "notes.txt", key: "notes.txt", bucket: "b").typeDescription == "TXT file")
    }

    @Test func typeDescriptionForAnExtensionlessObjectIsJustFile() {
        #expect(S3Item(kind: .object, name: "README", key: "README", bucket: "b").typeDescription == "File")
    }
}
