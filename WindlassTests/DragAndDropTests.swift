//
//  DragAndDropTests.swift
//  WindlassTests
//

import AppKit
import Foundation
import Testing
@testable import Windlass

/// Every way a drag starts or ends in the app, against its real views and the local S3 server:
/// rows dragged out to Finder, Finder files and folders dropped in, and rows dropped onto folder
/// and bucket rows, the table, breadcrumbs, sidebar connections, and another window — plus the
/// drops that must be refused. `DragHarness` explains how a drag is stood in for.
///
/// Skipped unless `Scripts/local-s3.sh start` is running.
@Suite(.tags(.localS3), .enabled(if: LocalS3.isRunning, "Start the local S3 server: Scripts/local-s3.sh start"))
struct DragAndDropTests {

    // MARK: Dragging out to Finder

    /// The regression test for two bugs in what Finder received: a ".txt" or ".md" file held the
    /// drag's JSON payload instead of the object, and other files had their extension doubled
    /// ("photo.jpg.jpeg", "report.pdf.pdf").
    @Test(arguments: ["notes.txt", "readme.md", "photo.jpg", "report.pdf", "archive.tar.gz", "Makefile"])
    func anObjectDraggedToFinderArrivesWithItsNameAndContents(name: String) async throws {
        try await Self.withHarness { f, h in
            try await f.put(name, "contents of \(name)")
            try await h.show(f.location(), on: f.primary)

            let writer = try #require(try h.writers(dragging: [name]).first)
            let file = try await DragHarness.fulfilPromise(writer, into: f.directory)

            #expect(file.lastPathComponent == name)
            #expect(try String(contentsOf: file, encoding: .utf8) == "contents of \(name)")
        }
    }

    @Test func aFolderDraggedToFinderArrivesAsAFolderOfEverythingInIt() async throws {
        try await Self.withHarness { f, h in
            try await f.put("dir/a.txt")
            try await f.put("dir/sub/b.txt")
            try await h.show(f.location(), on: f.primary)

            let folder = try await DragHarness.fulfilPromise(try h.writers(dragging: ["dir"])[0], into: f.directory)

            #expect(folder.lastPathComponent == "dir")
            #expect(try String(contentsOf: folder.appendingPathComponent("sub/b.txt"), encoding: .utf8) == "dir/sub/b.txt")
        }
    }

    @Test func aBucketDraggedToFinderArrivesAsAFolderOfItsContents() async throws {
        try await Self.withHarness { f, h in
            try await h.show(f.bucketsRoot(), on: f.primary)

            let folder = try await DragHarness.fulfilPromise(try h.writers(dragging: [LocalS3.fixed])[0],
                                                             into: f.directory)

            #expect(folder.lastPathComponent == LocalS3.fixed)
            for (path, contents) in LocalS3.fixedContents {
                #expect(try String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8) == contents)
            }
        }
    }

    @Test func severalRowsDraggedToFinderEachArrive() async throws {
        try await Self.withHarness { f, h in
            try await f.put("a.txt")
            try await f.put("b.txt")
            try await h.show(f.location(), on: f.primary)

            let writers = try h.writers(dragging: ["a.txt", "b.txt"])
            var names: [String] = []
            for writer in writers {
                names.append(try await DragHarness.fulfilPromise(writer, into: f.directory).lastPathComponent)
            }

            #expect(names.sorted() == ["a.txt", "b.txt"])
        }
    }

    // MARK: Dropping in from Finder

    @Test func finderFilesDroppedOnTheTableUploadIntoTheFolderShown() async throws {
        try await Self.withHarness { f, h in
            try await f.put("here/existing.txt")
            try await h.show(f.location("here/"), on: f.primary)
            h.beginFinderDrag([try f.localItem("one.txt"), try f.localItem("two.txt")])

            let outcome = try h.drop(at: try h.pointBelowRows())

            #expect(outcome.proposal == .copy && outcome.accepted)
            #expect(await f.settleAfterDrop())
            #expect(f.failures.isEmpty)
            #expect(try await f.keys() == ["here/existing.txt", "here/one.txt", "here/two.txt"])
            #expect(await waitUntil { h.browser.items.count == 3 }, "the folder shown refreshes")
        }
    }

    @Test func finderFilesDroppedOnAFolderRowUploadIntoThatFolder() async throws {
        try await Self.withHarness { f, h in
            try await f.put("inbox/existing.txt")
            try await h.show(f.location(), on: f.primary)
            h.beginFinderDrag([try f.localItem("new.txt")])

            let outcome = try h.drop(at: try h.point(onRow: "inbox"))

            #expect(outcome.proposal == .copy && outcome.accepted)
            #expect(await f.settleAfterDrop())
            #expect(try await f.keys() == ["inbox/existing.txt", "inbox/new.txt"])
        }
    }

    @Test func aFinderFolderDroppedUploadsItsWholeTree() async throws {
        try await Self.withHarness { f, h in
            try await h.show(f.location(), on: f.primary)
            h.beginFinderDrag([try f.localItem("album", files: ["a.jpg", "trip/b.jpg"])])

            #expect(try h.drop(at: try h.pointBelowRows()).accepted)

            #expect(await f.settleAfterDrop())
            #expect(f.failures.isEmpty)
            #expect(try await f.keys() == ["album/a.jpg", "album/trip/b.jpg"])
        }
    }

    @Test func finderFilesDroppedOnABreadcrumbUploadIntoThatFolder() async throws {
        try await Self.withHarness { f, h in
            try await f.put("a/b/x.txt")
            try await h.show(f.location("a/b/"), on: f.primary)
            // Bucket, run folder, a, b.
            let crumbs = try h.crumbPoints()
            try #require(crumbs.count == 4, "expected four droppable crumbs, found \(crumbs.count)")
            h.beginFinderDrag([try f.localItem("up.txt")])

            #expect(try h.drop(at: crumbs[2]).accepted)

            #expect(await f.settleAfterDrop())
            #expect(try await f.keys() == ["a/b/x.txt", "a/up.txt"])
        }
    }

    @Test func finderFilesAreRefusedWhereNothingCanLand() async throws {
        try await Self.withHarness { f, h in
            let file = try f.localItem("stray.txt")

            // A sidebar connection takes only the app's own items: it has no bucket to upload to.
            try await h.show(f.location(), on: f.primary)
            h.beginFinderDrag([file])
            #expect(try h.drop(at: try h.point(onConnection: f.secondary)).accepted == false)

            // The bucket list holds no objects.
            try await h.show(f.bucketsRoot(), on: f.primary)
            h.beginFinderDrag([file])
            #expect(try h.drop(at: try h.pointBelowRows()).accepted == false)

            #expect(await f.settle())
            #expect(f.transfers.transfers.isEmpty)
        }
    }

    // MARK: Dropping the app's own items

    /// Also the regression test for in-app drops resolving the rows' file promises: reading the
    /// items through `DropInfo.itemProviders(for:)` downloaded every dragged object (or bucket)
    /// alongside the move.
    @Test func anObjectDroppedOnAFolderRowMovesThere() async throws {
        try await Self.withHarness { f, h in
            try await f.put("a.txt", "alpha")
            try await f.put("dest/keep.txt")
            try await h.show(f.location(), on: f.primary)
            try h.beginDrag(["a.txt"])

            let outcome = try h.drop(at: try h.point(onRow: "dest"), from: try h.table)

            #expect(outcome.proposal == .move && outcome.accepted)
            #expect(await f.settle())
            #expect(f.failures.isEmpty)
            #expect(try await f.keys() == ["dest/a.txt", "dest/keep.txt"])
            #expect(try await f.contents(of: "dest/a.txt") == "alpha")
            #expect(f.downloads.isEmpty, "nothing was downloaded to make the drop")
        }
    }

    @Test func aMultiRowSelectionDroppedOnAFolderMovesTogether() async throws {
        try await Self.withHarness { f, h in
            try await f.put("a.txt")
            try await f.put("b.txt")
            try await f.put("dir/c.txt")
            try await f.put("dest/keep.txt")
            try await h.show(f.location(), on: f.primary)
            try h.beginDrag(["a.txt", "b.txt", "dir"])

            #expect(try h.drop(at: try h.point(onRow: "dest"), from: try h.table).accepted)

            #expect(await f.settle())
            #expect(try await f.keys() == ["dest/a.txt", "dest/b.txt", "dest/dir/c.txt", "dest/keep.txt"])
            #expect(f.downloads.isEmpty)
        }
    }

    @Test func anItemDroppedOnABreadcrumbMovesUpToThatFolder() async throws {
        try await Self.withHarness { f, h in
            try await f.put("a/b/x.txt")
            try await h.show(f.location("a/b/"), on: f.primary)
            let crumbs = try h.crumbPoints()
            try #require(crumbs.count == 4)
            try h.beginDrag(["x.txt"])

            let outcome = try h.drop(at: crumbs[2], from: try h.table)

            #expect(outcome.proposal == .move && outcome.accepted)
            #expect(await f.settle())
            #expect(try await f.keys() == ["a/x.txt"])
        }
    }

    @Test func itemsCannotBeDroppedWhereTheyAlreadyAre() async throws {
        try await Self.withHarness { f, h in
            try await f.put("a.txt")
            try await f.put("dir/b.txt")
            try await h.show(f.location(), on: f.primary)
            let table = try h.table

            // Into the folder it's already in: the table, or the current folder's crumb.
            try h.beginDrag(["a.txt"])
            #expect(try h.drop(at: try h.pointBelowRows(), from: table).accepted == false)
            try h.beginDrag(["a.txt"])
            #expect(try h.drop(at: try #require(try h.crumbPoints().last), from: table).accepted == false)
            // A folder into itself.
            try h.beginDrag(["dir"])
            #expect(try h.drop(at: try h.point(onRow: "dir"), from: table).accepted == false)

            #expect(await f.settle())
            #expect(f.transfers.transfers.isEmpty)
            #expect(try await f.keys() == ["a.txt", "dir/b.txt"])
        }
    }

    @Test func aDropIntoAWindowOnAnotherConnectionCopies() async throws {
        try await Self.withHarness { f, source in
            try await f.put("a.txt", "alpha")
            try await source.show(f.location(), on: f.primary)
            let target = DragHarness(f)
            try await target.show(f.location("copied/", in: LocalS3.other, on: f.secondary), on: f.secondary)
            try source.beginDrag(["a.txt"])

            let outcome = try target.drop(at: try target.pointBelowRows(), from: try source.table)
            await target.close()

            #expect(outcome.proposal == .copy && outcome.accepted, "crossing connections copies")
            #expect(await f.settle())
            #expect(f.failures.isEmpty)
            #expect(try await f.keys() == ["a.txt"], "the source is kept")
            #expect(try await f.keys(in: LocalS3.other) == ["copied/a.txt"])
            #expect(try await f.contents(of: "copied/a.txt", in: LocalS3.other) == "alpha")
        }
    }

    @Test func anItemDroppedOnABucketRowMovesToThatBucketsRoot() async throws {
        try await Self.withHarness { f, source in
            // It lands at the bucket's root, outside the run prefix, so its name must be the run's.
            let name = "dropped-\(f.run.dropLast()).txt"
            try await f.put(name)
            try await source.show(f.location(), on: f.primary)
            let target = DragHarness(f)
            try await target.show(f.bucketsRoot(), on: f.primary)
            try source.beginDrag([name])

            let outcome = try target.drop(at: try target.point(onRow: LocalS3.other), from: try source.table)
            await target.close()

            #expect(outcome.proposal == .move && outcome.accepted)
            #expect(await f.settle())
            let landed = try await f.s3.listAllKeys(connectionID: f.primary.id, bucket: LocalS3.other, prefix: name).keys
            try? await f.s3.deleteObjects(connectionID: f.primary.id, bucket: LocalS3.other, keys: Array(landed))
            #expect(landed == [name])
            #expect(try await f.keys().isEmpty)
        }
    }

    @Test func anItemDroppedOnASidebarConnectionAsksWhereToPutIt() async throws {
        try await Self.withHarness { f, h in
            try await f.put("a.txt")
            try await h.show(f.location(), on: f.primary)
            try h.beginDrag(["a.txt"])

            let outcome = try h.drop(at: try h.point(onConnection: f.secondary), from: try h.table)

            #expect(outcome.proposal == .copy && outcome.accepted)
            #expect(await waitUntil { h.window.attachedSheet != nil }, "the destination picker opens")
            #expect(f.transfers.transfers.isEmpty, "nothing moves until a destination is chosen")
            h.window.attachedSheet.map { h.window.endSheet($0) }
        }
    }

    // MARK: Drags that don't use the system drag pasteboard

    /// The regression test for a drop that moved the wrong folder. A folder dragged in from a Dock
    /// stack brings its own pasteboard, while the system drag pasteboard still held the folder
    /// dragged out to Finder before it. The drop read the latter, took it for an in-app drag, and
    /// *moved* that folder here — deleting it from where it was.
    @Test func aDragFromTheDockNeverActsOnTheItemsOfAnEarlierDrag() async throws {
        try await Self.withHarness { f, h in
            try await f.put("downloaded/a.txt")
            try await h.show(f.location(), on: f.primary)
            // Dragged out to Finder earlier: its items are still on the system drag pasteboard,
            // and as far as the app knows that drag never ended.
            try h.beginDrag(["downloaded"])
            try await h.show(f.location("elsewhere/"), on: f.primary)
            let dock = DragHarness.dockDrag([try f.localItem("fresh", files: ["new.txt"])])
            defer { dock.releaseGlobally() }

            let outcome = try h.drop(at: try h.pointBelowRows(), pasteboard: dock)

            #expect(outcome.proposal == .copy && outcome.accepted)
            #expect(await f.settleAfterDrop())
            #expect(f.failures.isEmpty)
            #expect(try await f.keys() == ["downloaded/a.txt", "elsewhere/fresh/new.txt"],
                    "the dragged folder is uploaded, and the earlier drag's folder stays where it was")
        }
    }

    @Test func aDragFromTheDockUploadsWhatWasDraggedNotAnEarlierDragsFiles() async throws {
        try await Self.withHarness { f, h in
            try await h.show(f.location(), on: f.primary)
            h.beginFinderDrag([try f.localItem("stale.txt")])
            let dock = DragHarness.dockDrag([try f.localItem("fresh.txt")])
            defer { dock.releaseGlobally() }

            #expect(try h.drop(at: try h.pointBelowRows(), pasteboard: dock).accepted)

            #expect(await f.settleAfterDrop())
            #expect(try await f.keys() == ["fresh.txt"])
        }
    }

    /// An in-app drop goes ahead only when the drag this app started and the drag pasteboard name
    /// the same items. Here the pasteboard holds another drag's items.
    @Test func anInAppDropThatCantBeConfirmedDoesNothing() async throws {
        try await Self.withHarness { f, h in
            try await f.put("a.txt")
            try await f.put("b.txt")
            try await f.put("dest/keep.txt")
            try await h.show(f.location(), on: f.primary)
            try h.beginDrag(["b.txt"])
            let started = try #require(f.environment.dragContext.payload)
            try h.beginDrag(["a.txt"])
            f.environment.dragContext.begin(started)

            #expect(try h.drop(at: try h.point(onRow: "dest"), from: try h.table).accepted == false)

            #expect(await f.settle())
            #expect(f.transfers.transfers.isEmpty)
            #expect(try await f.keys() == ["a.txt", "b.txt", "dest/keep.txt"])
        }
    }

    // MARK: Spring loading

    @Test func holdingADragOverAFolderOpensIt() async throws {
        try await Self.withHarness { f, h in
            try await f.put("a.txt")
            try await f.put("dest/x.txt")
            try await h.show(f.location(), on: f.primary)
            try h.beginDrag(["a.txt"])

            let hover = try await h.hover(at: try h.point(onRow: "dest"), from: try h.table) {
                h.browser.location == f.location("dest/")
            }

            #expect(hover.proposal == .move)
            #expect(hover.opened, "the folder opened under the drag")
        }
    }

    @Test func holdingADragOverAConnectionSwitchesToIt() async throws {
        try await Self.withHarness { f, h in
            try await f.put("a.txt")
            try await h.show(f.location(), on: f.primary)
            try h.beginDrag(["a.txt"])

            let hover = try await h.hover(at: try h.point(onConnection: f.secondary), from: try h.table) {
                h.browserWindow.activeConnectionID == f.secondary.id
            }

            #expect(hover.proposal == .copy)
            #expect(hover.opened, "the window switched to the connection under the drag")
        }
    }

    // MARK: Helpers

    /// Runs `body` with a fixture and a browser window on it, closing both afterwards.
    static func withHarness(_ body: (S3Fixture, DragHarness) async throws -> Void) async throws {
        try await S3Fixture.with { f in
            let harness = DragHarness(f)
            do {
                try await body(f, harness)
            } catch {
                await harness.close()
                throw error
            }
            await harness.close()
        }
    }
}
