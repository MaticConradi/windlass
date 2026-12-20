//
//  RetryPolicyTests.swift
//  WindlassTests
//

import AsyncHTTPClient
import Foundation
import NIOCore
import NIOHTTP1
import SotoS3
import Testing
@testable import Windlass

/// Which transport failures are retried. Matched by type, so these are behaviour checks —
/// a renamed case in a dependency already fails the build.
struct RetryPolicyTests {
    private struct Unrelated: Error {}

    @Test func cancellationIsNeverTransient() {
        #expect(!RetryPolicy.isTransient(CancellationError()))
    }

    @Test func httpClientTimeoutsAndDroppedConnectionsAreTransient() {
        for error in RetryPolicy.transientHTTPClientErrors {
            #expect(RetryPolicy.isTransient(error), "expected \(error) to be transient")
        }
    }

    @Test func otherHTTPClientErrorsAreFatal() {
        #expect(!RetryPolicy.isTransient(HTTPClientError.invalidURL))
        #expect(!RetryPolicy.isTransient(HTTPClientError.bodyLengthMismatch))
    }

    @Test func aResponseCutOffMidStreamIsTransient() {
        #expect(RetryPolicy.isTransient(HTTPParserError.invalidEOFState))
    }

    @Test func socketLevelFailuresAreTransient() {
        #expect(RetryPolicy.isTransient(IOError(errnoCode: ECONNRESET, reason: "read")))
        #expect(RetryPolicy.isTransient(IOError(errnoCode: EPIPE, reason: "write")))
        #expect(RetryPolicy.isTransient(ChannelError.ioOnClosedChannel))
        #expect(RetryPolicy.isTransient(ChannelError.alreadyClosed))
    }

    @Test func otherChannelErrorsAreFatal() {
        #expect(!RetryPolicy.isTransient(ChannelError.inappropriateOperationForState))
    }

    @Test func aStalledRequestBodyIsTransient() {
        // S3 answers 400 RequestTimeout when an upload's body stalls; the AWS SDKs retry it.
        #expect(RetryPolicy.isTransient(AWSResponseError(errorCode: "RequestTimeout")))
    }

    @Test func otherClientErrorsAreFatal() {
        #expect(!RetryPolicy.isTransient(AWSResponseError(errorCode: "AccessDenied")))
        #expect(!RetryPolicy.isTransient(AWSResponseError(errorCode: "NoSuchKey")))
    }

    @Test func aFailureReportedUnderASuccessStatusIsTransient() {
        #expect(RetryPolicy.isTransient(S3BodyError(code: "InternalError", message: nil)))
    }

    @Test func unrelatedErrorsAreFatal() {
        #expect(!RetryPolicy.isTransient(Unrelated()))
        #expect(!RetryPolicy.isTransient(S3Error.accessDenied))
    }
}
