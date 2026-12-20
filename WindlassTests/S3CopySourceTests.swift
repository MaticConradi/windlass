//
//  S3CopySourceTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

/// The `copySource` header names the object a server-side copy reads from. It now carries a
/// *source* bucket that can differ from the destination, so getting its encoding wrong would
/// silently read from the wrong place rather than fail loudly.
struct S3CopySourceTests {

    @Test func joinsBucketAndKey() {
        #expect(S3Service.copySource(bucket: "photos", key: "trips/sunset.jpg")
                == "photos/trips/sunset.jpg")
    }

    @Test func namesTheSourceBucketNotTheDestination() {
        // The whole point of the cross-bucket path: the header must say where to read.
        #expect(S3Service.copySource(bucket: "archive", key: "a.txt").hasPrefix("archive/"))
    }

    @Test func preservesPathSeparators() {
        #expect(S3Service.copySource(bucket: "b", key: "a/b/c/d.txt") == "b/a/b/c/d.txt")
    }

    // Sub-delimiters are exactly what `.urlPathAllowed` would leave raw, and a raw `?` or `#`
    // truncates the key server-side — so these must be escaped.
    @Test func escapesSubDelimitersThatWouldMisroute() {
        #expect(S3Service.copySource(bucket: "b", key: "a?b") == "b/a%3Fb")
        #expect(S3Service.copySource(bucket: "b", key: "a#b") == "b/a%23b")
        #expect(S3Service.copySource(bucket: "b", key: "a&b") == "b/a%26b")
        #expect(S3Service.copySource(bucket: "b", key: "a=b") == "b/a%3Db")
        #expect(S3Service.copySource(bucket: "b", key: "a+b") == "b/a%2Bb")
    }

    @Test func escapesSpacesAndPercentSigns() {
        #expect(S3Service.copySource(bucket: "b", key: "my file.txt") == "b/my%20file.txt")
        #expect(S3Service.copySource(bucket: "b", key: "100%.txt") == "b/100%25.txt")
    }

    @Test func leavesUnreservedCharactersAlone() {
        #expect(S3Service.copySource(bucket: "b", key: "a-b_c.d~e") == "b/a-b_c.d~e")
    }

    @Test func escapesNonASCII() {
        #expect(S3Service.copySource(bucket: "b", key: "café.txt") == "b/caf%C3%A9.txt")
    }

    @Test func escapesABucketNameNeedingIt() {
        // Bucket names are conventionally tame, but the header is one string — encode both
        // halves or a surprising name would break the split.
        #expect(S3Service.copySource(bucket: "my bucket", key: "a.txt") == "my%20bucket/a.txt")
    }
}
