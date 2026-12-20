//
//  S3PathTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

struct S3PathTests {

    @Test func leafNameStripsTheCurrentPrefix() {
        #expect(S3Path.leafName(ofKey: "photos/cat.jpg", underPrefix: "photos/") == "cat.jpg")
        #expect(S3Path.leafName(ofKey: "cat.jpg", underPrefix: "") == "cat.jpg")
    }

    @Test func leafNameReturnsTheWholeKeyWhenThePrefixDoesNotMatch() {
        #expect(S3Path.leafName(ofKey: "a/b.jpg", underPrefix: "z/") == "a/b.jpg")
    }

    @Test func folderNameStripsPrefixAndTrailingDelimiter() {
        #expect(S3Path.folderName(forCommonPrefix: "photos/2024/", underPrefix: "photos/") == "2024")
        #expect(S3Path.folderName(forCommonPrefix: "top/", underPrefix: "") == "top")
    }

    @Test func parentPrefixWalksUpOneLevel() {
        #expect(S3Path.parentPrefix(of: "a/b/c/") == "a/b/")
        #expect(S3Path.parentPrefix(of: "a/") == "")
        #expect(S3Path.parentPrefix(of: "") == "")
    }

    @Test func folderMarkerMatchesOnlyTheCurrentPrefix() {
        #expect(S3Path.isFolderMarker(key: "a/", forPrefix: "a/"))
        #expect(!S3Path.isFolderMarker(key: "a/b", forPrefix: "a/"))
        // At the bucket root there is no marker to hide.
        #expect(!S3Path.isFolderMarker(key: "", forPrefix: ""))
    }

    @Test func breadcrumbsAccumulateCumulativePrefixes() {
        let crumbs = S3Path.breadcrumbs(forPrefix: "a/b/")
        #expect(crumbs.map(\.name) == ["a", "b"])
        #expect(crumbs.map(\.prefix) == ["a/", "a/b/"])
    }

    @Test func breadcrumbsAreEmptyAtTheRoot() {
        #expect(S3Path.breadcrumbs(forPrefix: "").isEmpty)
    }

    @Test func joinAppendsAFolderDelimiter() {
        #expect(S3Path.join(prefix: "a/", name: "b", isFolder: true) == "a/b/")
    }

    @Test func joinLeavesAnObjectKeyWithoutADelimiter() {
        #expect(S3Path.join(prefix: "a/", name: "file.txt", isFolder: false) == "a/file.txt")
    }

    @Test func joinStripsSlashesFromTheNameSoItCannotEscapeThePrefix() {
        // A pasted "/b/" must not double the delimiter or reach outside the parent.
        #expect(S3Path.join(prefix: "a/", name: "/b/", isFolder: true) == "a/b/")
    }

    @Test func joinWorksAtTheBucketRoot() {
        #expect(S3Path.join(prefix: "", name: "top", isFolder: true) == "top/")
    }

    @Test func rebaseReRootsAKeyKeepingItsSuffix() {
        #expect(S3Path.rebase(key: "a/b/c.txt", from: "a/", to: "x/y/") == "x/y/b/c.txt")
    }

    @Test func rebaseFromTheBucketRootPrependsTheDestination() {
        #expect(S3Path.rebase(key: "b/c.txt", from: "", to: "dest/") == "dest/b/c.txt")
    }

    @Test func rebaseToTheBucketRootStripsTheSourcePrefix() {
        #expect(S3Path.rebase(key: "a/b/c.txt", from: "a/", to: "") == "b/c.txt")
    }

    // MARK: fileURL

    private static let exportRoot = URL(fileURLWithPath: "/tmp/export")

    @Test func fileURLReproducesTheKeyBelowThePrefix() {
        #expect(S3Path.fileURL(forKey: "a/b/c.txt", underPrefix: "a/", in: Self.exportRoot)?.path
                == "/tmp/export/b/c.txt")
    }

    @Test func fileURLRefusesAKeyThatWouldEscapeTheRoot() {
        // Legal S3 keys, but not safe paths: each would resolve outside the root, or to it.
        #expect(S3Path.fileURL(forKey: "a/../../etc/passwd", underPrefix: "a/", in: Self.exportRoot) == nil)
        #expect(S3Path.fileURL(forKey: "..", underPrefix: "", in: Self.exportRoot) == nil)
        #expect(S3Path.fileURL(forKey: "./x", underPrefix: "", in: Self.exportRoot) == nil)
    }

    @Test func fileURLRefusesAKeyWithNothingLeftToName() {
        // A folder's own marker is exactly its prefix, so nothing remains to name a file.
        #expect(S3Path.fileURL(forKey: "a/", underPrefix: "a/", in: Self.exportRoot) == nil)
        #expect(S3Path.fileURL(forKey: "", underPrefix: "", in: Self.exportRoot) == nil)
    }

    @Test func fileURLSkipsEmptySegments() {
        #expect(S3Path.fileURL(forKey: "x//y.txt", underPrefix: "", in: Self.exportRoot)?.path
                == "/tmp/export/x/y.txt")
    }

    @Test func rebasePrependsTheWholeKeyWhenTheSourcePrefixDoesNotMatch() {
        // leafName returns the whole key when the prefix doesn't match, so it lands verbatim
        // under the destination rather than being corrupted by a bad dropFirst.
        #expect(S3Path.rebase(key: "a/b.txt", from: "z/", to: "dest/") == "dest/a/b.txt")
    }
}
