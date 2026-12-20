//
//  MultipartCopyTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

private nonisolated let mebibyte: Int64 = 1024 * 1024
private nonisolated let gibibyte: Int64 = 1024 * mebibyte

/// Just past the single-copy limit, typical large sizes, and the largest object S3 stores.
private nonisolated let largeSizes: [Int64] = [5 * gibibyte + 1, 6 * gibibyte, 100 * gibibyte + 12_345, 5 * 1024 * gibibyte]

/// The plan for copying an object too big for one `CopyObject` request, and the tags it
/// carries over. The copy itself needs a server that implements `UploadPartCopy`.
struct MultipartCopyTests {
    // MARK: Part ranges

    @Test(arguments: largeSizes)
    func partsCoverTheWholeObjectInOrder(size: Int64) {
        let ranges = S3Service.copyPartRanges(forSize: size)

        #expect(ranges.first?.lowerBound == 0)
        #expect(ranges.last?.upperBound == size - 1)
        #expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound + 1 == $1.lowerBound })
    }

    @Test(arguments: largeSizes)
    func partsStayWithinS3sLimits(size: Int64) {
        let ranges = S3Service.copyPartRanges(forSize: size)

        #expect(ranges.count <= 10_000)
        // Every part but the last at least 5 MiB, and none over 5 GiB.
        #expect(ranges.dropLast().allSatisfy { Int64($0.count) >= 5 * mebibyte })
        #expect(ranges.allSatisfy { Int64($0.count) <= 5 * gibibyte })
    }

    @Test func aSixGibibyteObjectCopiesInTwelveEqualParts() {
        let ranges = S3Service.copyPartRanges(forSize: 6 * gibibyte)

        #expect(ranges.count == 12)
        #expect(ranges.allSatisfy { Int64($0.count) == 512 * mebibyte })
    }

    @Test func aByteOverTheLimitIsItsOwnLastPart() {
        let ranges = S3Service.copyPartRanges(forSize: 5 * gibibyte + 1)

        #expect(ranges.count == 11)
        #expect(ranges.last == (5 * gibibyte)...(5 * gibibyte))
    }

    // MARK: Tags

    @Test func tagsBecomeAQueryString() {
        #expect(S3Service.taggingQuery([(key: "project", value: "alpha"), (key: "team", value: "data")])
                == "project=alpha&team=data")
    }

    @Test func tagKeysAndValuesArePercentEncoded() {
        // A raw `&` or `=` would split the tag set in the wrong place, and a space or `+` would
        // read back as something else.
        #expect(S3Service.taggingQuery([(key: "cost center", value: "a&b=c+d")]) == "cost%20center=a%26b%3Dc%2Bd")
        #expect(S3Service.taggingQuery([(key: "owner", value: "zoë")]) == "owner=zo%C3%AB")
    }

    @Test func noTagsMakeAnEmptyQuery() {
        #expect(S3Service.taggingQuery([]).isEmpty)
    }
}
