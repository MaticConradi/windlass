//
//  FileDropSupportTests.swift
//  WindlassTests
//

import AppKit
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Windlass

struct FileDropSupportTests {

    // MARK: What counts as a file drop

    @Test func aPlainFinderDropIsAccepted() {
        #expect(FileDropSupport.acceptsFileDrop(hasInAppItems: false, hasFileURLs: true,
                                                acceptsFiles: true, destinationBucket: "photos"))
    }

    @Test func anInAppDragIsNeverAFileDrop() {
        // An object drag advertises the Finder file promise it carries, so it has to be
        // judged as an in-app drop or not at all — otherwise an item that can't land here
        // gets rescued by the upload path and round-trips through a download.
        #expect(!FileDropSupport.acceptsFileDrop(hasInAppItems: true, hasFileURLs: true,
                                                 acceptsFiles: true, destinationBucket: "photos"))
    }

    @Test func aFileDropNeedsABucket() {
        // The bucket list and a sidebar connection have no destination of their own.
        #expect(!FileDropSupport.acceptsFileDrop(hasInAppItems: false, hasFileURLs: true,
                                                 acceptsFiles: true, destinationBucket: nil))
    }

    @Test func aTargetThatRefusesFilesRefusesThem() {
        #expect(!FileDropSupport.acceptsFileDrop(hasInAppItems: false, hasFileURLs: true,
                                                 acceptsFiles: false, destinationBucket: "photos"))
    }

    @Test func aDragCarryingNoFileURLsIsNotAFileDrop() {
        #expect(!FileDropSupport.acceptsFileDrop(hasInAppItems: false, hasFileURLs: false,
                                                 acceptsFiles: true, destinationBucket: "photos"))
    }

    // MARK: Filtering out our own drag exports

    @Test func anOrdinaryFinderURLSurvives() {
        let scratch = URL(fileURLWithPath: "/tmp/si.conradi.Windlass.scratch")
        let dropped = URL(fileURLWithPath: "/Users/someone/Desktop/photos")

        #expect(FileDropSupport.uploadableURLs(from: [dropped], scratchRoot: scratch) == [dropped])
    }

    @Test func ourOwnExportIsDropped() {
        // Belt and braces against a re-upload loop: dragging an object out and back in
        // should not download-then-upload the same object.
        let scratch = URL(fileURLWithPath: "/tmp/si.conradi.Windlass.scratch")
        let export = scratch.appendingPathComponent("ABC-123/report.pdf")

        #expect(FileDropSupport.uploadableURLs(from: [export], scratchRoot: scratch).isEmpty)
    }

    @Test func aSiblingSharingTheScratchNamePrefixIsKept() {
        // The scratch root carries no trailing separator, so a `hasPrefix` string compare
        // would swallow this one — it is a different directory entirely.
        let scratch = URL(fileURLWithPath: "/tmp/si.conradi.Windlass.scratch")
        let sibling = URL(fileURLWithPath: "/tmp/si.conradi.Windlass.scratch-backup/a.txt")

        #expect(FileDropSupport.uploadableURLs(from: [sibling], scratchRoot: scratch) == [sibling])
    }

    @Test func aScratchExportReachedThroughASymlinkIsStillDropped() throws {
        // The temporary directory can sit behind a symlink, so comparing the paths as
        // handed to us would miss and let our own export back in.
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileDropSupportTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let scratch = base.appendingPathComponent("scratch", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch.appendingPathComponent("ABC"),
                                                withIntermediateDirectories: true)
        // A real export exists on disk by the time it can be dragged, which is what lets
        // `resolvingSymlinksInPath` see through the link.
        try Data("x".utf8).write(to: scratch.appendingPathComponent("ABC/report.pdf"))
        let link = base.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: scratch)

        let export = link.appendingPathComponent("ABC/report.pdf")

        #expect(FileDropSupport.uploadableURLs(from: [export], scratchRoot: scratch).isEmpty)
    }

    @Test func aMixedDropKeepsOnlyTheForeignURLs() {
        let scratch = URL(fileURLWithPath: "/tmp/si.conradi.Windlass.scratch")
        let export = scratch.appendingPathComponent("ABC/report.pdf")
        let dropped = URL(fileURLWithPath: "/Users/someone/Desktop/a.txt")

        #expect(FileDropSupport.uploadableURLs(from: [export, dropped], scratchRoot: scratch) == [dropped])
    }

    @Test func anEmptyDropYieldsNothing() {
        #expect(FileDropSupport.uploadableURLs(from: [], scratchRoot: URL(fileURLWithPath: "/tmp/s"))
                    .isEmpty)
    }

    // MARK: Reading URLs off a pasteboard

    /// The regression test for the drop bug: a pasteboard carrying file URLs must yield
    /// those URLs. The app previously read them through an `NSItemProvider` *after*
    /// `performDrop` returned, by which point the drag pasteboard was gone and every load
    /// came back empty — an accepted drop that silently did nothing.
    @Test func readsFileURLsOffAPasteboard() {
        let pasteboard = NSPasteboard(name: .init("si.conradi.Windlass.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()

        let file = URL(fileURLWithPath: "/tmp/a.txt")
        let folder = URL(fileURLWithPath: "/tmp/photos")
        pasteboard.writeObjects([file as NSURL, folder as NSURL])

        #expect(Set(FileDropSupport.fileURLs(from: pasteboard).map(\.path)) == ["/tmp/a.txt", "/tmp/photos"])
    }

    @Test func aFolderIsReadTheSameWayAsAFile() {
        // Folders are the case originally reported. `public.folder` does not conform to
        // `public.file-url`, so anything keyed off the dragged item's *content* type
        // misses them; reading NSURLs off the pasteboard does not.
        #expect(!UTType.folder.conforms(to: .fileURL))

        let pasteboard = NSPasteboard(name: .init("si.conradi.Windlass.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects([URL(fileURLWithPath: "/tmp/photos") as NSURL])

        #expect(FileDropSupport.fileURLs(from: pasteboard).map(\.path) == ["/tmp/photos"])
    }

    @Test func aPasteboardWithNoFileURLsYieldsNone() {
        // A promise-only drag (Mail, Photos) carries no public.file-url flavor.
        let pasteboard = NSPasteboard(name: .init("si.conradi.Windlass.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("just text", forType: .string)

        #expect(FileDropSupport.fileURLs(from: pasteboard).isEmpty)
    }

    // MARK: Registered types

    @Test func everyTargetRegistersTheSameTypes() {
        // One list, shared by the table background, folder/bucket rows, and breadcrumbs.
        #expect(FileDropSupport.acceptedTypes == [.s3ItemDrag, .fileURL])
        // A sidebar connection has no bucket, so it routes in-app items only.
        #expect(FileDropSupport.inAppOnlyTypes == [.s3ItemDrag])
    }
}
