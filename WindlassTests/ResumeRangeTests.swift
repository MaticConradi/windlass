//
//  ResumeRangeTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

/// Pins the `Content-Range` parsing that a resumed download's progress and
/// restart-vs-append decision depend on.
struct ResumeRangeTests {
    @Test func readsTheTotalFromAWellFormedRange() {
        #expect(ResumableDownloader.totalSize(fromContentRange: "bytes 0-99/1000") == 1000)
    }

    @Test func readsTheTotalOfAResumedRange() {
        // The shape a resumed GET returns: the tail of the object, whole size at the end.
        #expect(ResumableDownloader.totalSize(fromContentRange: "bytes 500-999/1000") == 1000)
    }

    @Test func anUnknownTotalIsNil() {
        // "*" means the server won't say how big the object is.
        #expect(ResumableDownloader.totalSize(fromContentRange: "bytes 0-99/*") == nil)
    }

    @Test func anAbsentHeaderIsNil() {
        // A plain 200 has no Content-Range; that's what tells `download` the server
        // ignored its Range header and the file must be restarted, not appended to.
        #expect(ResumableDownloader.totalSize(fromContentRange: nil) == nil)
    }

    @Test func aHeaderWithoutASlashIsNil() {
        #expect(ResumableDownloader.totalSize(fromContentRange: "bytes 0-99") == nil)
    }

    @Test func aNonNumericTotalIsNil() {
        #expect(ResumableDownloader.totalSize(fromContentRange: "bytes 0-99/banana") == nil)
    }

    @Test func anEmptyHeaderIsNil() {
        #expect(ResumableDownloader.totalSize(fromContentRange: "") == nil)
    }

    @Test func aZeroLengthObjectReportsZero() {
        #expect(ResumableDownloader.totalSize(fromContentRange: "bytes 0-0/0") == 0)
    }
}
