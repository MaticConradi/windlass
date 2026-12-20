//
//  ErrorInSuccessMiddlewareTests.swift
//  WindlassTests
//

import Foundation
import NIOCore
import Testing
@testable import Windlass

/// A failure S3 reports under a `200 OK` is recognized as one — and a result never is.
struct ErrorInSuccessMiddlewareTests {
    private func failure(in body: String) -> S3BodyError? {
        ErrorInSuccessMiddleware.error(in: ByteBuffer(string: body))
    }

    @Test func anErrorDocumentIsTheFailureItDescribes() {
        let error = failure(in: """
            <?xml version="1.0" encoding="UTF-8"?>
            <Error><Code>InternalError</Code><Message>We encountered an internal error. Please try again.</Message></Error>
            """)

        #expect(error == S3BodyError(code: "InternalError",
                                     message: "We encountered an internal error. Please try again."))
    }

    @Test func keepAliveWhitespaceAheadOfTheDocumentIsIgnored() {
        // A long `CompleteMultipartUpload` pads its response with whitespace while it works.
        let error = failure(in: "  \n\n <?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<Error><Code>SlowDown</Code></Error>")

        #expect(error?.code == "SlowDown")
    }

    @Test func aResultIsNotAFailure() {
        #expect(failure(in: """
            <?xml version="1.0" encoding="UTF-8"?>
            <CopyObjectResult><ETag>"9b2cf535f27731c974343645a3985328"</ETag><LastModified>2026-10-09T12:00:00.000Z</LastModified></CopyObjectResult>
            """) == nil)
    }

    @Test func anEmptyBodyIsNotAFailure() {
        #expect(failure(in: "") == nil)
    }

    @Test func itReadsLikeAnyOtherS3Error() {
        guard case .accessDenied = S3Error.from(S3BodyError(code: "AccessDenied", message: "Access Denied")) else {
            Issue.record("expected the code to be classified as .accessDenied")
            return
        }
    }
}
