//
//  UploadEnumeratorTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

struct UploadEnumeratorTests {
    @Test func keysReproduceTheUploadedFolderItself() throws {
        let tree = try TemporaryDirectory(files: ["photos/a.jpg", "photos/nested/b.jpg"])
        let entries = UploadEnumerator.entries(
            topURL: tree.url.appendingPathComponent("photos"), prefix: "")

        // The top folder's own name is part of every key, so dropping a folder onto a
        // bucket creates the folder rather than scattering its contents at the root.
        #expect(Set(entries.map(\.key)) == ["photos/a.jpg", "photos/nested/b.jpg"])
    }

    @Test func prefixIsPrependedToEveryKey() throws {
        let tree = try TemporaryDirectory(files: ["photos/a.jpg", "photos/nested/b.jpg"])
        let entries = UploadEnumerator.entries(
            topURL: tree.url.appendingPathComponent("photos"), prefix: "trip/")

        #expect(Set(entries.map(\.key)) == ["trip/photos/a.jpg", "trip/photos/nested/b.jpg"])
    }

    @Test func hiddenFilesAreSkipped() throws {
        let tree = try TemporaryDirectory(files: ["photos/a.jpg", "photos/.DS_Store"])
        let entries = UploadEnumerator.entries(
            topURL: tree.url.appendingPathComponent("photos"), prefix: "")

        #expect(entries.map(\.key) == ["photos/a.jpg"])
    }

    @Test func directoriesThemselvesAreNotEntries() throws {
        let tree = try TemporaryDirectory(files: ["photos/nested/b.jpg"])
        let entries = UploadEnumerator.entries(
            topURL: tree.url.appendingPathComponent("photos"), prefix: "")

        // Only regular files upload; "photos/nested" is implied by the key.
        #expect(entries.count == 1)
        #expect(entries[0].key == "photos/nested/b.jpg")
    }

    @Test func sizeIsReadFromDisk() throws {
        let tree = try TemporaryDirectory(files: ["photos/a.jpg"])
        let fileURL = tree.url.appendingPathComponent("photos/a.jpg")
        let expected = Int64(try Data(contentsOf: fileURL).count)

        let entries = UploadEnumerator.entries(
            topURL: tree.url.appendingPathComponent("photos"), prefix: "")

        #expect(entries[0].size == expected)
        #expect(UploadEnumerator.fileSize(of: fileURL) == expected)
    }

    @Test func aSingleFileIsKeyedByItsNameAlone() throws {
        let tree = try TemporaryDirectory(files: ["a.jpg"])
        let fileURL = tree.url.appendingPathComponent("a.jpg")

        #expect(UploadEnumerator.relativePath(of: fileURL, from: tree.url) == "a.jpg")
    }

    @Test func relativePathJoinsNestedComponentsWithTheS3Delimiter() throws {
        let tree = try TemporaryDirectory(files: ["photos/nested/b.jpg"])
        let fileURL = tree.url.appendingPathComponent("photos/nested/b.jpg")

        #expect(UploadEnumerator.relativePath(of: fileURL, from: tree.url) == "photos/nested/b.jpg")
    }

    @Test func relativePathIgnoresATrailingSlashOnTheBase() throws {
        let tree = try TemporaryDirectory(files: ["photos/a.jpg"])
        let base = URL(fileURLWithPath: tree.url.path + "/")
        let fileURL = tree.url.appendingPathComponent("photos/a.jpg")

        #expect(UploadEnumerator.relativePath(of: fileURL, from: base) == "photos/a.jpg")
    }

    @Test func fileSizeOfAMissingFileIsZero() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("does-not-exist-\(UUID().uuidString)")

        #expect(UploadEnumerator.fileSize(of: missing) == 0)
    }

    @Test func enumeratingAMissingFolderYieldsNothing() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("does-not-exist-\(UUID().uuidString)")

        #expect(UploadEnumerator.entries(topURL: missing, prefix: "").isEmpty)
    }

    @Test func aPackageUploadsAsAWholeTree() throws {
        // S3 can't store a directory as one opaque file, so skipping package descendants
        // would upload nothing at all for an .rtfd/.app — a drop that silently did nothing.
        let tree = try TemporaryDirectory(files: ["Doc.rtfd/TXT.rtf", "Doc.rtfd/img.png"])
        let entries = UploadEnumerator.entries(
            topURL: tree.url.appendingPathComponent("Doc.rtfd"), prefix: "")

        #expect(Set(entries.map(\.key)) == ["Doc.rtfd/TXT.rtf", "Doc.rtfd/img.png"])
    }

    @Test func aNestedPackageInsideADroppedFolderIsWalkedToo() throws {
        let tree = try TemporaryDirectory(files: ["notes/Doc.rtfd/TXT.rtf", "notes/a.txt"])
        let entries = UploadEnumerator.entries(
            topURL: tree.url.appendingPathComponent("notes"), prefix: "")

        #expect(Set(entries.map(\.key)) == ["notes/Doc.rtfd/TXT.rtf", "notes/a.txt"])
    }

    @Test func anEmptyFolderYieldsNothing() throws {
        let tree = try TemporaryDirectory()
        let empty = try tree.directory("empty")

        // The caller must report this rather than let the drop evaporate.
        #expect(UploadEnumerator.entries(topURL: empty, prefix: "").isEmpty)
    }

    @Test func aFolderOfOnlyHiddenFilesYieldsNothing() throws {
        let tree = try TemporaryDirectory(files: ["photos/.DS_Store"])

        #expect(UploadEnumerator.entries(
            topURL: tree.url.appendingPathComponent("photos"), prefix: "").isEmpty)
    }
}
