//
//  MultipartUploadTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

private nonisolated let mebibyte: Int64 = 1024 * 1024
private nonisolated let gibibyte: Int64 = 1024 * mebibyte

/// The most 16 MiB parts can cover: S3 takes at most 10,000 parts.
private nonisolated let largestAtTheBasePartSize: Int64 = 10_000 * 16 * mebibyte

/// Just past the multipart threshold, a typical large file, either side of the size 16 MiB parts
/// stop covering, and the largest object S3 stores.
private nonisolated let uploadSizes: [Int64] = [
    16 * mebibyte + 1, gibibyte + 12_345, largestAtTheBasePartSize, largestAtTheBasePartSize + 1,
    200 * gibibyte, 5 * 1024 * gibibyte,
]

/// The plan for uploading a file in parts.
struct MultipartUploadTests {
    @Test(arguments: uploadSizes)
    func partsCoverTheWholeFileInOrder(size: Int64) {
        let ranges = S3Service.uploadPartRanges(forSize: size)

        #expect(ranges.first?.lowerBound == 0)
        #expect(ranges.last?.upperBound == size - 1)
        #expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound + 1 == $1.lowerBound })
    }

    @Test(arguments: uploadSizes)
    func partsStayWithinS3sLimits(size: Int64) {
        let ranges = S3Service.uploadPartRanges(forSize: size)

        #expect(ranges.count <= 10_000)
        // Every part but the last at least 5 MiB, and none over 5 GiB.
        #expect(ranges.dropLast().allSatisfy { Int64($0.count) >= 5 * mebibyte })
        #expect(ranges.allSatisfy { Int64($0.count) <= 5 * gibibyte })
    }

    @Test func aFileUploadsIn16MiBPartsWithTheRemainderLast() {
        let ranges = S3Service.uploadPartRanges(forSize: 100 * mebibyte)

        #expect(ranges.count == 7)
        #expect(ranges.dropLast().allSatisfy { Int64($0.count) == 16 * mebibyte })
        #expect(ranges.last.map { Int64($0.count) } == 4 * mebibyte)
    }

    @Test func aFileTooBigFor16MiBPartsGetsLargerOnes() {
        // At a fixed 16 MiB, this file would need part 10,001 — which S3 refuses, failing the
        // upload only after everything before it had been sent.
        let ranges = S3Service.uploadPartRanges(forSize: 200 * gibibyte)

        #expect(ranges.count == 10_000)
        #expect(Int64(ranges[0].count) > 16 * mebibyte)
    }
}
