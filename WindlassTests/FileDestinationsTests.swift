//
//  FileDestinationsTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

struct FileDestinationsTests {
    @Test func anUncontestedNameIsUsedAsIs() throws {
        let dir = try TemporaryDirectory()

        #expect(FileDestinations.unique("report.pdf", in: dir.url).lastPathComponent == "report.pdf")
    }

    @Test func aTakenNameGetsACounterBeforeTheExtension() throws {
        let dir = try TemporaryDirectory(files: ["report.pdf"])

        #expect(FileDestinations.unique("report.pdf", in: dir.url).lastPathComponent == "report 2.pdf")
    }

    @Test func theCounterWalksPastEveryTakenName() throws {
        let dir = try TemporaryDirectory(files: ["report.pdf", "report 2.pdf", "report 3.pdf"])

        #expect(FileDestinations.unique("report.pdf", in: dir.url).lastPathComponent == "report 4.pdf")
    }

    @Test func anExtensionlessNameGetsATrailingCounter() throws {
        let dir = try TemporaryDirectory(files: ["README"])

        #expect(FileDestinations.unique("README", in: dir.url).lastPathComponent == "README 2")
    }

    @Test func aDotfileIsTreatedAsAnExtensionlessName() throws {
        let dir = try TemporaryDirectory(files: [".gitignore"])

        // `pathExtension` of ".gitignore" is empty and `deletingPathExtension` leaves it
        // whole, so the counter lands at the end rather than mangling the leading dot.
        #expect(FileDestinations.unique(".gitignore", in: dir.url).lastPathComponent == ".gitignore 2")
    }

    @Test func multipleExtensionsKeepOnlyTheLastOne() throws {
        let dir = try TemporaryDirectory(files: ["archive.tar.gz"])

        #expect(FileDestinations.unique("archive.tar.gz", in: dir.url).lastPathComponent == "archive.tar 2.gz")
    }

    @Test func aReservedNameCountsAsTakenThoughNoFileExists() throws {
        let dir = try TemporaryDirectory(files: ["report.pdf"])
        // A queued download of another "report.pdf" holds "report 2.pdf" but hasn't written it.
        let reserved: Set<URL> = [dir.url.appendingPathComponent("report 2.pdf")]

        #expect(FileDestinations.unique("report.pdf", in: dir.url, reserved: reserved).lastPathComponent
                == "report 3.pdf")
    }

    @Test func aReservationClaimsTheNameInEveryCase() throws {
        let dir = try TemporaryDirectory()
        // A queued download of "README.md" holds the name; "Readme.md" would be the same file
        // on a case-insensitive volume, so it must not be handed out again.
        let reserved: Set<URL> = [dir.url.appendingPathComponent("README.md")]

        #expect(FileDestinations.unique("Readme.md", in: dir.url, reserved: reserved).lastPathComponent
                == "Readme 2.md")
    }

    @Test func aFolderNameIsNumberedAtItsEndThoughItHasADot() throws {
        let dir = try TemporaryDirectory()
        _ = try dir.directory("example.com")

        // A folder's dots don't start an extension: "example 2.com" would read as another site.
        #expect(FileDestinations.unique("example.com", in: dir.url, isDirectory: true).lastPathComponent
                == "example.com 2")
    }

    @Test func aFolderNameIsNumberedPastAnExistingFileOfThatName() throws {
        let dir = try TemporaryDirectory(files: ["photos"])

        #expect(FileDestinations.unique("photos", in: dir.url, isDirectory: true).lastPathComponent
                == "photos 2")
    }

    @Test func numberingMatchesFinder() {
        #expect(FileDestinations.numbered("report.pdf", 2) == "report 2.pdf")
        #expect(FileDestinations.numbered("README", 3) == "README 3")
        #expect(FileDestinations.numbered("v1.2", 2, isDirectory: true) == "v1.2 2")
    }

    @Test func theResultAlwaysSitsInTheRequestedDirectory() throws {
        let dir = try TemporaryDirectory(files: ["report.pdf"])

        let result = FileDestinations.unique("report.pdf", in: dir.url)

        #expect(result.deletingLastPathComponent().standardizedFileURL == dir.url.standardizedFileURL)
    }
}
