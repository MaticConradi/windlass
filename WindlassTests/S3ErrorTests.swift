//
//  S3ErrorTests.swift
//  WindlassTests
//

import AsyncHTTPClient
import Foundation
import NIOCore
import SotoCore
import Testing
@testable import Windlass

struct S3ErrorTests {

    private struct Boom: Error {}

    // MARK: message(for:)

    @Test func messageUsesTheFriendlyDescription() {
        #expect(S3Error.message(for: S3Error.accessDenied) == S3Error.accessDenied.errorDescription)
        #expect(S3Error.message(for: S3Error.noSuchKey).contains("no longer exists"))
    }

    @Test func messageIsNeverEmptyForAPlainError() {
        #expect(!S3Error.message(for: Boom()).isEmpty)
    }

    // MARK: Typed operation errors

    @Test func partialListingNamesTheOperation() {
        let message = S3Error.partialListing(operation: "delete “Photos”").errorDescription ?? ""
        #expect(message.contains("delete “Photos”"))
        #expect(message.contains("nothing was changed"))
    }

    @Test func missingPartETagNamesThePartAndKey() {
        let message = S3Error.missingPartETag(part: 3, key: "big.zip").errorDescription ?? ""
        #expect(message.contains("part 3"))
        #expect(message.contains("big.zip"))
    }

    @Test func deleteFailedPluralizesTheCountAndIncludesTheDetail() {
        let message = S3Error.deleteFailed(count: 2, detail: "a: denied\nb: denied").errorDescription ?? ""
        #expect(message.contains("2 objects"))
        #expect(message.contains("a: denied"))
    }

    @Test func multipartUploadFailedToStartHasAMessage() {
        #expect(S3Error.multipartUploadFailedToStart.errorDescription?.isEmpty == false)
    }

    @Test func aFailedPreconditionMeansTheObjectChanged() {
        // The provider's own wording ("At least one of the pre-conditions you specified did not
        // hold") says nothing useful; the only requests it refuses this way named the version
        // they started reading.
        guard case .objectChanged = S3Error.from(AWSResponseError(errorCode: "PreconditionFailed")) else {
            Issue.record("expected .objectChanged")
            return
        }
    }

    // MARK: from(_:)

    @Test func propagatingLeavesCancellationUnchanged() {
        // A cancelled operation must stay a `CancellationError` so callers can tell it
        // apart from a failure; mapping it would surface the user's own cancel as a red
        // failure row.
        #expect(S3Error.propagating(CancellationError()) is CancellationError)
    }

    @Test func propagatingMapsRealFailuresToS3Error() {
        #expect(S3Error.propagating(S3Error.noSuchBucket) is S3Error)
    }

    @Test func anExistingS3ErrorPassesThroughUnchanged() {
        guard case .noSuchBucket = S3Error.from(S3Error.noSuchBucket) else {
            Issue.record("expected .noSuchBucket to pass through")
            return
        }
    }

    @Test func transportURLErrorsMapToEndpointUnreachable() {
        let codes: [URLError.Code] = [
            .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
            .notConnectedToInternet, .timedOut, .networkConnectionLost, .secureConnectionFailed,
        ]
        for code in codes {
            guard case .endpointUnreachable = S3Error.from(URLError(code)) else {
                Issue.record("expected .endpointUnreachable for \(code)")
                return
            }
        }
    }

    @Test func nonTransportURLErrorsFallBackToUnderlying() {
        guard case .underlying = S3Error.from(URLError(.badURL)) else {
            Issue.record("expected .underlying")
            return
        }
    }

    // `NIOConnectionError` is also mapped, but its initializer isn't public, so it can't be
    // constructed here.
    @Test func refusedOrDroppedConnectionsMapToEndpointUnreachable() {
        let errors: [any Error] = [
            IOError(errnoCode: ECONNREFUSED, reason: "connect"),
            IOError(errnoCode: ECONNRESET, reason: "read"),
            HTTPClientError.connectTimeout,
        ]
        for error in errors {
            guard case .endpointUnreachable = S3Error.from(error) else {
                Issue.record("expected .endpointUnreachable for \(error)")
                return
            }
        }
    }

    @Test func otherTransportErrorsAreNotReportedAsUnreachable() {
        let errors: [any Error] = [IOError(errnoCode: EACCES, reason: "open"), HTTPClientError.invalidURL]
        for error in errors {
            guard case .underlying = S3Error.from(error) else {
                Issue.record("expected .underlying for \(error)")
                return
            }
        }
    }
}
