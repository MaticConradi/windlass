//
//  UserMetadataHeaderMiddlewareTests.swift
//  WindlassTests
//

import Foundation
import SotoS3
import Testing
@testable import Windlass

/// An object's user metadata is found whatever case the server sends its header names in.
struct UserMetadataHeaderMiddlewareTests {
    @Test func capitalizedMetadataNamesAreLowercased() {
        // What a Go server sends for `x-amz-meta-camera`.
        let headers = UserMetadataHeaderMiddleware.normalized(["X-Amz-Meta-Camera": "X-T5"])

        #expect(headers.map { $0.name } == ["x-amz-meta-camera"])
        #expect(headers.map { $0.value } == ["X-T5"])
    }

    @Test func otherHeadersAreLeftAsTheyCame() {
        let headers = UserMetadataHeaderMiddleware.normalized([
            "Content-Type": "image/jpeg", "ETag": "\"abc\"", "x-amz-meta-lens": "23mm",
        ])

        #expect(headers.map { $0.name } == ["Content-Type", "ETag", "x-amz-meta-lens"])
    }
}
