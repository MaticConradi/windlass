//
//  ObjectHeadersTests.swift
//  WindlassTests
//

import Foundation
import SotoS3
import Testing
@testable import Windlass

/// The headers a copy carries: what a read of the source reports is what the write of the copy
/// sends again.
struct ObjectHeadersTests {
    /// Every header set, each to a different value, so a field that's dropped or crossed with
    /// another shows up as a mismatch.
    private static let headers = ObjectHeaders(
        contentType: "text/html; charset=utf-8", cacheControl: "public, max-age=3600",
        contentDisposition: "attachment; filename=\"page.html\"", contentEncoding: "gzip",
        contentLanguage: "sl", expires: "Thu, 01 Jan 2032 00:00:00 GMT",
        websiteRedirectLocation: "/elsewhere.html", metadata: ["camera": "X-T5", "lens": "23mm"])

    // MARK: Reading

    @Test func aHeadReportsEveryHeader() {
        let h = Self.headers
        let head = S3.HeadObjectOutput(
            cacheControl: h.cacheControl, contentDisposition: h.contentDisposition,
            contentEncoding: h.contentEncoding, contentLanguage: h.contentLanguage,
            contentType: h.contentType, expires: h.expires, metadata: h.metadata,
            websiteRedirectLocation: h.websiteRedirectLocation)

        #expect(ObjectHeaders(head) == h)
    }

    @Test func aGetReportsEveryHeader() {
        let h = Self.headers
        let object = S3.GetObjectOutput(
            body: AWSHTTPBody(), cacheControl: h.cacheControl, contentDisposition: h.contentDisposition,
            contentEncoding: h.contentEncoding, contentLanguage: h.contentLanguage,
            contentType: h.contentType, expires: h.expires, metadata: h.metadata,
            websiteRedirectLocation: h.websiteRedirectLocation)

        #expect(ObjectHeaders(object) == h)
    }

    @Test func anObjectWithNoHeadersReportsNone() {
        #expect(ObjectHeaders(S3.HeadObjectOutput()) == ObjectHeaders())
    }

    // MARK: Writing

    @Test func anUploadSendsEveryHeader() {
        let request = S3.PutObjectRequest(body: AWSHTTPBody(), bucket: "site", contentLength: 0,
                                          key: "page.html", headers: Self.headers, storageClass: .standardIa)

        #expect(ObjectHeaders(sentBy: request) == Self.headers)
        #expect(request.storageClass == .standardIa)
    }

    @Test func aMultipartUploadSendsEveryHeader() {
        let request = S3.CreateMultipartUploadRequest(bucket: "site", key: "page.html", headers: Self.headers,
                                                      storageClass: .glacierIr, tagging: "project=alpha")

        #expect(ObjectHeaders(sentBy: request) == Self.headers)
        #expect(request.storageClass == .glacierIr)
        #expect(request.tagging == "project=alpha")
    }

    // MARK: Guessed from a name

    @Test func aFilesTypeIsGuessedFromItsExtension() {
        #expect(ObjectHeaders(forFileNamed: "report.pdf").contentType == "application/pdf")
        #expect(ObjectHeaders(forFileNamed: "photos/2026/beach.jpg").contentType == "image/jpeg")
    }

    @Test func aDotInAFolderNameIsNotAnExtension() {
        #expect(ObjectHeaders(forFileNamed: "builds.v2/README").contentType == nil)
    }
}

/// What a request sends, gathered back into `ObjectHeaders` so it compares in one go.
private extension ObjectHeaders {
    init(sentBy request: S3.PutObjectRequest) {
        self.init(contentType: request.contentType, cacheControl: request.cacheControl,
                  contentDisposition: request.contentDisposition, contentEncoding: request.contentEncoding,
                  contentLanguage: request.contentLanguage, expires: request.expires,
                  websiteRedirectLocation: request.websiteRedirectLocation, metadata: request.metadata ?? [:])
    }

    init(sentBy request: S3.CreateMultipartUploadRequest) {
        self.init(contentType: request.contentType, cacheControl: request.cacheControl,
                  contentDisposition: request.contentDisposition, contentEncoding: request.contentEncoding,
                  contentLanguage: request.contentLanguage, expires: request.expires,
                  websiteRedirectLocation: request.websiteRedirectLocation, metadata: request.metadata ?? [:])
    }
}
