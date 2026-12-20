//
//  DownloadPlanTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

struct DownloadPlanTests {
    /// Each planned file's path joined with "/", by key.
    private func paths(_ plan: DownloadPlan.Plan) -> [String: String] {
        Dictionary(uniqueKeysWithValues: plan.files.map { ($0.key, $0.path.joined(separator: "/")) })
    }

    // MARK: Layout

    @Test func filesLandRelativeToTheDownloadedFolder() {
        let plan = DownloadPlan.make(keys: ["photos/a.jpg", "photos/2024/b.jpg"],
                                     sizes: ["photos/a.jpg": 3, "photos/2024/b.jpg": 5], prefix: "photos/")

        #expect(paths(plan) == ["photos/a.jpg": "a.jpg", "photos/2024/b.jpg": "2024/b.jpg"])
        #expect(plan.directories == [["2024"]])
        #expect(plan.files.map(\.size).sorted() == [3, 5])
        #expect(plan.skipped.isEmpty)
    }

    @Test func aWholeBucketLaysOutFromItsRoot() {
        let plan = DownloadPlan.make(keys: ["a.txt", "docs/b.txt"], prefix: "")

        #expect(paths(plan) == ["a.txt": "a.txt", "docs/b.txt": "docs/b.txt"])
        #expect(plan.directories == [["docs"]])
    }

    @Test func everyDirectoryIsListedAfterItsParent() {
        let plan = DownloadPlan.make(keys: ["x/a/b/c/file.txt"], prefix: "x/")

        #expect(plan.directories == [["a"], ["a", "b"], ["a", "b", "c"]])
    }

    @Test func folderMarkersBecomeFoldersEvenWhenEmpty() {
        let plan = DownloadPlan.make(keys: ["photos/", "photos/empty/", "photos/a.jpg"], prefix: "photos/")

        // The downloaded folder's own marker adds nothing; the nested one is reproduced.
        #expect(plan.directories == [["empty"]])
        #expect(plan.files.map(\.key) == ["photos/a.jpg"])
    }

    @Test func aFolderWithOnlyItsMarkerPlansNothing() {
        let plan = DownloadPlan.make(keys: ["photos/"], prefix: "photos/")

        #expect(plan.directories.isEmpty)
        #expect(plan.files.isEmpty)
        #expect(plan.skipped.isEmpty)
    }

    @Test func emptySegmentsCollapse() {
        let plan = DownloadPlan.make(keys: ["p/a//b.txt"], prefix: "p/")

        #expect(paths(plan) == ["p/a//b.txt": "a/b.txt"])
    }

    @Test func aMissingSizeCountsAsZero() {
        let plan = DownloadPlan.make(keys: ["a.txt"], prefix: "")

        #expect(plan.files.map(\.size) == [0])
    }

    // MARK: Keys that can't be saved as they are

    @Test func keysThatWouldEscapeTheFolderAreLeftOut() {
        let plan = DownloadPlan.make(keys: ["p/../evil.txt", "p/./x.txt", "p/a/../../b", "p/ok.txt"], prefix: "p/")

        #expect(plan.files.map(\.key) == ["p/ok.txt"])
        #expect(Set(plan.skipped) == ["p/../evil.txt", "p/./x.txt", "p/a/../../b"])
        // Nothing they named is created either.
        #expect(plan.directories.isEmpty)
    }

    @Test func dotsInsideANameAreFine() {
        let plan = DownloadPlan.make(keys: ["p/..hidden", "p/a.../b"], prefix: "p/")

        #expect(paths(plan) == ["p/..hidden": "..hidden", "p/a.../b": "a.../b"])
    }

    @Test func aFileWhoseNameAFolderNeedsIsNumbered() {
        // "a/b" is an object, and also the folder that holds "a/b/c.txt".
        let plan = DownloadPlan.make(keys: ["a/b", "a/b/c.txt"], prefix: "a/")

        #expect(paths(plan) == ["a/b": "b 2", "a/b/c.txt": "b/c.txt"])
        #expect(plan.directories == [["b"]])
    }

    @Test func aFileWhoseNameAnEmptyFolderNeedsIsNumbered() {
        let plan = DownloadPlan.make(keys: ["a/b", "a/b/"], prefix: "a/")

        #expect(paths(plan) == ["a/b": "b 2"])
        #expect(plan.directories == [["b"]])
    }

    @Test func namesThatDifferOnlyInCaseAreNumbered() {
        let plan = DownloadPlan.make(keys: ["p/Photo.JPG", "p/photo.jpg"], prefix: "p/")

        // Sorted, "Photo.JPG" comes first and keeps its name.
        #expect(paths(plan) == ["p/Photo.JPG": "Photo.JPG", "p/photo.jpg": "photo 2.jpg"])
    }

    @Test func namesThatDifferOnlyInNormalizationAreNumbered() {
        let composed = "p/caf\u{E9}.txt"       // "é" as one scalar
        let decomposed = "p/cafe\u{301}.txt"   // "e" + combining acute
        let plan = DownloadPlan.make(keys: [composed, decomposed], prefix: "p/")

        // Swift strings compare these as equal, so they can't be told apart by key here.
        #expect(plan.files.count == 2)
        #expect(plan.files.map { $0.path.last! } == ["caf\u{E9}.txt", "caf\u{E9} 2.txt"])
    }

    @Test func aNumberedNameNeverTakesAnotherKeysOwnName() {
        let plan = DownloadPlan.make(keys: ["p/X.txt", "p/x.txt", "p/x 2.txt"], prefix: "p/")

        #expect(paths(plan) == ["p/X.txt": "X.txt", "p/x 2.txt": "x 2.txt", "p/x.txt": "x 3.txt"])
    }

    @Test func foldersThatDifferOnlyInCaseShareOneFolderButKeepTheirFiles() {
        let plan = DownloadPlan.make(keys: ["p/A/x.txt", "p/a/x.txt", "p/a/y.txt"], prefix: "p/")

        // Both spellings are created, so either volume finds the folder its files name; on a
        // case-insensitive one they're the same folder, so the second "x.txt" is numbered.
        #expect(plan.directories == [["A"], ["a"]])
        #expect(paths(plan) == ["p/A/x.txt": "A/x.txt", "p/a/x.txt": "a/x 2.txt", "p/a/y.txt": "a/y.txt"])
    }

    @Test func theSameListingAlwaysLaysOutTheSameWay() {
        let keys = ["p/b", "p/B", "p/b/c", "p/a.txt", "p/A.txt"]

        let first = DownloadPlan.make(keys: keys, prefix: "p/")
        let second = DownloadPlan.make(keys: keys.reversed(), prefix: "p/")

        #expect(first == second)
    }

    @Test func noTwoFilesShareAPathOnACaseInsensitiveVolume() {
        let keys = ["p/a", "p/A", "p/a 2", "p/A 2", "p/a/x", "p/A/x", "p/a.txt", "p/A.TXT", "p/a 2.txt"]
        let plan = DownloadPlan.make(keys: keys, prefix: "p/")

        let folded = plan.files.map { $0.path.joined(separator: "/").lowercased() }
        let folders = Set(plan.directories.map { $0.joined(separator: "/").lowercased() })
        #expect(Set(folded).count == folded.count)
        #expect(folders.isDisjoint(with: folded))
        #expect(plan.files.count == keys.count)
    }

    // MARK: Paths on disk

    @Test func aPlannedPathResolvesUnderTheRoot() {
        let root = URL(fileURLWithPath: "/tmp/download", isDirectory: true)

        #expect(DownloadPlan.url(of: ["a", "b.txt"], in: root).path == "/tmp/download/a/b.txt")
    }
}
