//
//  OperationsIntegrationTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

/// Every file operation the app offers, run for real against the local S3 server through the
/// same entry points the UI calls — `BrowserViewModel` for browsing and new folders,
/// `TransferCoordinator` for everything that moves bytes — and checked by reading the server back.
///
/// Skipped unless `Scripts/local-s3.sh start` is running. Drag and drop has its own suite
/// (`DragAndDropTests`), which ends in these same operations.
@Suite(.tags(.localS3), .enabled(if: LocalS3.isRunning, "Start the local S3 server: Scripts/local-s3.sh start"))
struct OperationsIntegrationTests {

    // MARK: Browsing

    @Test func browsesBucketsFoldersAndBack() async throws {
        try await S3Fixture.with { f in
            try await f.put("photos/a.jpg")
            try await f.put("notes.txt")
            let browser = BrowserViewModel(s3: f.s3, store: f.store)
            defer { Task { await browser.activate(connection: nil) } }

            await browser.activate(connection: f.primary)
            try await Self.waitForListing(browser, at: f.bucketsRoot())
            #expect(Set(browser.items.map(\.name)).isSuperset(of: [LocalS3.scratch, LocalS3.other, LocalS3.fixed]))

            browser.navigate(to: f.location())
            try await Self.waitForListing(browser, at: f.location())
            #expect(browser.displayItems.map(\.name) == ["photos", "notes.txt"], "folders are listed first")

            browser.open(try #require(browser.items.first { $0.name == "photos" }))
            try await Self.waitForListing(browser, at: f.location("photos/"))
            #expect(browser.items.map(\.name) == ["a.jpg"])

            browser.goUp()
            try await Self.waitForListing(browser, at: f.location())
            #expect(browser.selectedItems.map(\.name) == ["photos"], "going up selects the folder just left")

            browser.goBack()
            try await Self.waitForListing(browser, at: f.location("photos/"))
            browser.goForward()
            try await Self.waitForListing(browser, at: f.location())
        }
    }

    @Test func aNewFolderAppearsInTheListing() async throws {
        try await S3Fixture.with { f in
            let browser = BrowserViewModel(s3: f.s3, store: f.store)
            defer { Task { await browser.activate(connection: nil) } }
            await browser.activate(connection: f.primary)
            browser.navigate(to: f.location())
            try await Self.waitForListing(browser, at: f.location())

            browser.createFolder(named: "Fresh")

            #expect(await waitUntil { browser.items.contains { $0.kind == .folder && $0.name == "Fresh" } },
                    "the new folder shows once the listing refreshes")
            #expect(browser.operationError == nil)
        }
    }

    // MARK: Upload

    @Test func uploadsAFile() async throws {
        try await S3Fixture.with { f in
            let file = try f.localItem("report.pdf")

            f.transfers.uploadItems([file], to: f.location("in/"), window: f.windowID)

            #expect(await f.settle())
            #expect(f.failures.isEmpty)
            #expect(try await f.keys() == ["in/report.pdf"])
            #expect(try await f.contents(of: "in/report.pdf") == "report.pdf")
            let metadata = try await f.s3.metadata(connectionID: f.primary.id, bucket: LocalS3.scratch,
                                                   key: f.run + "in/report.pdf")
            #expect(metadata.headers.contentType == "application/pdf")
        }
    }

    @Test func uploadsAFolderTree() async throws {
        try await S3Fixture.with { f in
            let folder = try f.localItem("album", files: ["a.jpg", "sub/b.jpg"])
            let loose = try f.localItem("loose.txt")

            f.transfers.uploadItems([folder, loose], to: f.location(), window: f.windowID)

            #expect(await f.settle())
            #expect(f.failures.isEmpty)
            #expect(try await f.keys() == ["album/a.jpg", "album/sub/b.jpg", "loose.txt"])
            #expect(try await f.contents(of: "album/sub/b.jpg") == "sub/b.jpg")
        }
    }

    @Test func anUploadThatWouldOverwriteAsksThenReplaces() async throws {
        try await S3Fixture.with { f in
            try await f.put("x.txt", "old")
            let file = try f.localItem("x.txt")

            f.transfers.uploadItems([file], to: f.location(), window: f.windowID)

            let prompt = try await Self.waitForPrompt(f)
            #expect(prompt.conflictCount == 1 && prompt.totalCount == 1)
            #expect(try await f.contents(of: "x.txt") == "old", "nothing is written before the answer")
            f.transfers.resolveConflict(prompt.id, with: .replaceConflicts)
            #expect(await f.settle())
            #expect(try await f.contents(of: "x.txt") == "x.txt")
        }
    }

    @Test func skippingConflictsUploadsOnlyTheRest() async throws {
        try await S3Fixture.with { f in
            try await f.put("x.txt", "old")
            let files = [try f.localItem("x.txt"), try f.localItem("y.txt")]

            f.transfers.uploadItems(files, to: f.location(), window: f.windowID)

            let prompt = try await Self.waitForPrompt(f)
            #expect(prompt.conflictCount == 1 && prompt.totalCount == 2)
            f.transfers.resolveConflict(prompt.id, with: .skipConflicts)
            #expect(await f.settle())
            #expect(try await f.contents(of: "x.txt") == "old")
            #expect(try await f.contents(of: "y.txt") == "y.txt")
        }
    }

    @Test func cancellingAConflictPromptWritesNothing() async throws {
        try await S3Fixture.with { f in
            try await f.put("x.txt", "old")
            let files = [try f.localItem("x.txt"), try f.localItem("y.txt")]

            f.transfers.uploadItems(files, to: f.location(), window: f.windowID)

            let prompt = try await Self.waitForPrompt(f)
            f.transfers.resolveConflict(prompt.id, with: .cancel)
            #expect(await f.settle())
            #expect(try await f.keys() == ["x.txt"])
            #expect(try await f.contents(of: "x.txt") == "old")
        }
    }

    // MARK: Download

    /// Downloads land in the user's real Downloads folder — the only place the sandbox lets the
    /// app save to unasked — under a name unique to this run, and are removed afterwards.
    @Test func downloadsAnObjectAndAFolderToDownloads() async throws {
        try await S3Fixture.with { f in
            let name = "windlass-test-\(f.run.dropLast()).txt"
            try await f.put(name, "hello")
            try await f.put("pack/a.txt")
            try await f.put("pack/deep/b.txt")
            let folder = S3Item(kind: .folder, name: "windlass-test-\(f.run.dropLast())", key: f.run + "pack/",
                                bucket: LocalS3.scratch)

            f.transfers.downloadToDownloads(f.object(name), connectionID: f.primary.id)
            f.transfers.downloadToDownloads(folder, connectionID: f.primary.id)

            #expect(await f.settle())
            let saved = f.downloads.compactMap(\.localURL)
            defer { saved.forEach { try? FileManager.default.removeItem(at: $0) } }
            #expect(f.failures.isEmpty)
            let file = try #require(saved.first { $0.lastPathComponent == name })
            #expect(try String(contentsOf: file, encoding: .utf8) == "hello")
            let tree = try #require(saved.first { $0.lastPathComponent == folder.name })
            #expect(try String(contentsOf: tree.appendingPathComponent("deep/b.txt"), encoding: .utf8) == "pack/deep/b.txt")
        }
    }

    // MARK: Export (what a drag to Finder downloads)

    @Test func exportsAnObjectAFolderAndABucket() async throws {
        try await S3Fixture.with { f in
            try await f.put("doc.md", "# doc")
            try await f.put("dir/a.txt")
            try await f.put("dir/sub/b.txt")

            let file = try await f.transfers.export(f.object("doc.md"), connectionID: f.primary.id) { _ in }
            #expect(file.lastPathComponent == "doc.md")
            #expect(try String(contentsOf: file, encoding: .utf8) == "# doc")

            let folder = try await f.transfers.export(f.folder("dir/"), connectionID: f.primary.id) { _ in }
            #expect(folder.lastPathComponent == "dir")
            #expect(try String(contentsOf: folder.appendingPathComponent("sub/b.txt"), encoding: .utf8) == "dir/sub/b.txt")

            let bucket = try await f.transfers.export(f.bucket(LocalS3.fixed), connectionID: f.primary.id) { _ in }
            #expect(bucket.lastPathComponent == LocalS3.fixed)
            for (path, contents) in LocalS3.fixedContents {
                #expect(try String(contentsOf: bucket.appendingPathComponent(path), encoding: .utf8) == contents)
            }
            #expect(f.downloads.count == 3 && f.downloads.allSatisfy { $0.state == .completed },
                    "each export shows as a finished row in the transfers list")
        }
    }

    // MARK: Quick Look

    @Test func previewDownloadsTheObjectForQuickLook() async throws {
        try await S3Fixture.with { f in
            try await f.put("look.txt", "peek")
            let preview = PreviewController(s3: f.s3)

            preview.preview(f.object("look.txt"), connectionID: f.primary.id)

            #expect(await waitUntil { preview.url != nil || preview.failure != nil })
            #expect(preview.failure == nil)
            let url = try #require(preview.url)
            #expect(try String(contentsOf: url, encoding: .utf8) == "peek")
        }
    }

    // MARK: Rename

    @Test func renamesAnObject() async throws {
        try await S3Fixture.with { f in
            try await f.put("old.txt", "body")

            f.transfers.renameItem(f.object("old.txt"), to: "new.txt", in: f.location(), window: f.windowID)

            #expect(await f.settle())
            #expect(f.failures.isEmpty)
            #expect(try await f.keys() == ["new.txt"])
            #expect(try await f.contents(of: "new.txt") == "body")
        }
    }

    @Test func renamesAFolderWithEverythingInIt() async throws {
        try await S3Fixture.with { f in
            try await f.put("dir/a.txt")
            try await f.put("dir/sub/b.txt")

            f.transfers.renameItem(f.folder("dir/"), to: "renamed", in: f.location(), window: f.windowID)

            #expect(await f.settle())
            #expect(f.failures.isEmpty)
            #expect(try await f.keys() == ["renamed/a.txt", "renamed/sub/b.txt"])
        }
    }

    // MARK: Move

    /// What the Move to… sheet runs.
    @Test func movesObjectsAndFoldersWithinABucket() async throws {
        try await S3Fixture.with { f in
            try await f.put("a.txt")
            try await f.put("dir/b.txt")
            try await f.put("dest/keep.txt")

            f.transfers.moveItems([f.object("a.txt"), f.folder("dir/")], from: f.location(),
                                  toPrefix: f.run + "dest/", window: f.windowID)

            #expect(await f.settle())
            #expect(f.failures.isEmpty)
            #expect(try await f.keys() == ["dest/a.txt", "dest/dir/b.txt", "dest/keep.txt"])
            #expect(try await f.contents(of: "dest/dir/b.txt") == "dir/b.txt")
        }
    }

    @Test func movesUpOutOfAFolder() async throws {
        try await S3Fixture.with { f in
            try await f.put("deep/inner/a.txt")

            f.transfers.transfer([f.object("deep/inner/a.txt")], from: f.location("deep/inner/"),
                                 to: f.location(), move: true, window: f.windowID)

            #expect(await f.settle())
            #expect(try await f.keys() == ["a.txt"])
        }
    }

    @Test func movesToAnotherBucketOnTheSameConnection() async throws {
        try await S3Fixture.with { f in
            try await f.put("a.txt")
            try await f.put("dir/b.txt")

            f.transfers.transfer([f.object("a.txt"), f.folder("dir/")], from: f.location(),
                                 to: f.location("landed/", in: LocalS3.other), move: true, window: f.windowID)

            #expect(await f.settle())
            #expect(f.failures.isEmpty)
            #expect(try await f.keys().isEmpty, "the sources are gone")
            #expect(try await f.keys(in: LocalS3.other) == ["landed/a.txt", "landed/dir/b.txt"])
        }
    }

    // MARK: Copy

    /// Two connections are two sessions, so this is the download-then-upload path a copy between
    /// providers or accounts takes.
    @Test func copiesToAnotherConnectionKeepingTheSources() async throws {
        try await S3Fixture.with { f in
            try await f.put("a.txt", "alpha")
            try await f.put("dir/b.txt")

            f.transfers.transfer([f.object("a.txt"), f.folder("dir/")], from: f.location(),
                                 to: f.location("copied/", in: LocalS3.other, on: f.secondary),
                                 move: false, window: f.windowID)

            #expect(await f.settle())
            #expect(f.failures.isEmpty)
            #expect(try await f.keys() == ["a.txt", "dir/b.txt"])
            #expect(try await f.keys(in: LocalS3.other) == ["copied/a.txt", "copied/dir/b.txt"])
            #expect(try await f.contents(of: "copied/a.txt", in: LocalS3.other) == "alpha")
        }
    }

    @Test func movesToAnotherConnectionRemovingTheSources() async throws {
        try await S3Fixture.with { f in
            try await f.put("a.txt")

            f.transfers.transfer([f.object("a.txt")], from: f.location(),
                                 to: f.location("moved/", in: LocalS3.other, on: f.secondary),
                                 move: true, window: f.windowID)

            #expect(await f.settle())
            #expect(f.failures.isEmpty)
            #expect(try await f.keys().isEmpty)
            #expect(try await f.keys(in: LocalS3.other) == ["moved/a.txt"])
        }
    }

    @Test func copiesWithinTheSameConnection() async throws {
        try await S3Fixture.with { f in
            try await f.put("a.txt")

            f.transfers.transfer([f.object("a.txt")], from: f.location(), to: f.location("dup/"),
                                 move: false, window: f.windowID)

            #expect(await f.settle())
            #expect(try await f.keys() == ["a.txt", "dup/a.txt"])
        }
    }

    @Test func aCopyOverExistingObjectsAsksFirst() async throws {
        try await S3Fixture.with { f in
            try await f.put("a.txt", "new")
            try await f.put("dest/a.txt", "old")

            f.transfers.transfer([f.object("a.txt")], from: f.location(), to: f.location("dest/"),
                                 move: false, window: f.windowID)

            let prompt = try await Self.waitForPrompt(f)
            f.transfers.resolveConflict(prompt.id, with: .skipConflicts)
            #expect(await f.settle())
            #expect(try await f.contents(of: "dest/a.txt") == "old")
        }
    }

    /// A bucket's *contents* land in the destination folder, not a folder named after it.
    @Test func copiesAWholeBucketsContents() async throws {
        try await S3Fixture.with { f in
            // From the bucket list of the other connection: the cross-session path.
            f.transfers.transfer([f.bucket(LocalS3.fixed)], from: f.bucketsRoot(on: f.secondary),
                                 to: f.location("poured/"), move: false, window: f.windowID)
            // And within one connection: the server-side path.
            f.transfers.transfer([f.bucket(LocalS3.fixed)], from: f.bucketsRoot(),
                                 to: f.location("server-side/", in: LocalS3.other), move: false, window: f.windowID)

            #expect(await f.settle())
            #expect(f.failures.isEmpty)
            let expected = Set(LocalS3.fixedContents.keys)
            let poured = try await f.keys()
            let serverSide = try await f.keys(in: LocalS3.other)
            #expect(poured == Set(expected.map { "poured/" + $0 }))
            #expect(serverSide == Set(expected.map { "server-side/" + $0 }))
        }
    }

    // MARK: Delete

    @Test func deletesObjectsAndFoldersRecursively() async throws {
        try await S3Fixture.with { f in
            try await f.put("a.txt")
            try await f.put("b.txt")
            try await f.put("dir/c.txt")
            try await f.put("dir/sub/d.txt")
            try await f.put("keep.txt")

            f.transfers.deleteItems([f.object("a.txt"), f.object("b.txt"), f.folder("dir/")], in: f.location())

            #expect(await f.settle())
            #expect(f.failures.isEmpty)
            #expect(try await f.keys() == ["keep.txt"])
        }
    }

    // MARK: Helpers

    /// Waits for `browser` to finish listing `location`.
    static func waitForListing(_ browser: BrowserViewModel, at location: S3Location) async throws {
        let loaded = await waitUntil(timeout: .seconds(10)) {
            browser.location == location && browser.loadState != .loading
        }
        try #require(loaded, "listing \(location.prefix) didn't finish")
        try #require(browser.loadState == .loaded, "listing \(location.prefix) failed: \(browser.loadState)")
    }

    /// Waits for the operation just started to stop at a Replace/Skip prompt in the test's window.
    static func waitForPrompt(_ f: S3Fixture) async throws -> ConflictRequest {
        let asked = await waitUntil(timeout: .seconds(10)) { f.transfers.pendingConflict != nil }
        let prompt = try #require(f.transfers.pendingConflict, asked ? "" : "no prompt was asked")
        #expect(prompt.windowID == f.windowID)
        return prompt
    }
}
