//
//  UploadPlanTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

struct UploadPlanTests {

    // MARK: Expanding one dropped item

    @Test func aFileBecomesOneEntryUnderTheDestinationPrefix() throws {
        let tree = try TemporaryDirectory(files: ["a.txt"])
        let fileURL = tree.url.appendingPathComponent("a.txt")

        let item = UploadPlan.expand(topURL: fileURL, prefix: "trip/", isDirectory: false)

        #expect(!item.isFolder)
        #expect(item.entries.map(\.key) == ["trip/a.txt"])
        #expect(item.entries[0].size == Int64("a.txt".utf8.count))
    }

    @Test func aFileAtTheBucketRootKeepsItsBareName() throws {
        let tree = try TemporaryDirectory(files: ["a.txt"])
        let fileURL = tree.url.appendingPathComponent("a.txt")

        #expect(UploadPlan.expand(topURL: fileURL, prefix: "", isDirectory: false)
                    .entries.map(\.key) == ["a.txt"])
    }

    @Test func aFolderExpandsToItsTreeAndKeepsItsOwnName() throws {
        let tree = try TemporaryDirectory(files: ["photos/a.jpg", "photos/nested/b.jpg"])

        let item = UploadPlan.expand(topURL: tree.url.appendingPathComponent("photos"),
                                     prefix: "trip/", isDirectory: true)

        #expect(item.isFolder)
        #expect(Set(item.entries.map(\.key)) == ["trip/photos/a.jpg", "trip/photos/nested/b.jpg"])
    }

    @Test func anEmptyFolderExpandsToNothing() throws {
        let tree = try TemporaryDirectory()
        let empty = try tree.directory("empty")

        let item = UploadPlan.expand(topURL: empty, prefix: "", isDirectory: true)

        #expect(item.isFolder)
        #expect(item.entries.isEmpty)
    }

    // MARK: Splitting a drop

    @Test func itemsWithFilesUploadAndEmptyOnesAreReported() {
        let good = UploadPlan.Item(topURL: URL(fileURLWithPath: "/tmp/photos"), isFolder: true,
                                   entries: [UploadEntry(url: URL(fileURLWithPath: "/tmp/photos/a.jpg"),
                                                         key: "photos/a.jpg", size: 3)])
        let empty = UploadPlan.Item(topURL: URL(fileURLWithPath: "/tmp/empty"), isFolder: true,
                                    entries: [])

        let plan = UploadPlan.plan([good, empty])

        #expect(plan.items == [good])
        #expect(plan.skipped == [empty.topURL])
    }

    @Test func aDropWhereEverythingIsEmptyHasNothingToUpload() {
        let empty = UploadPlan.Item(topURL: URL(fileURLWithPath: "/tmp/empty"), isFolder: true,
                                    entries: [])

        let plan = UploadPlan.plan([empty])

        // The caller must report a failure here — this case used to return in silence and
        // the drop simply evaporated.
        #expect(plan.items.isEmpty)
        #expect(plan.skipped == [empty.topURL])
    }

    // MARK: The message the user sees

    @Test func theEmptyDropMessageNamesTheItems() {
        let message = UploadPlan.emptyDropMessage(skipped: [URL(fileURLWithPath: "/tmp/empty")])

        #expect(message == "“empty” had no files to upload.")
    }

    @Test func theEmptyDropMessageNamesEveryItem() {
        let message = UploadPlan.emptyDropMessage(skipped: [
            URL(fileURLWithPath: "/tmp/one"), URL(fileURLWithPath: "/tmp/two"),
        ])

        #expect(message == "“one”, “two” had no files to upload.")
    }

    @Test func theEmptyDropMessageFallsBackWhenNothingIsNamed() {
        #expect(UploadPlan.emptyDropMessage(skipped: []) == "Nothing to upload.")
    }
}
