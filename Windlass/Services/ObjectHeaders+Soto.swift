//
//  ObjectHeaders+Soto.swift
//  Windlass
//

import SotoS3

/// A Soto response that reports an object's headers. `HeadObject` and `GetObject` name them
/// identically, so one initializer reads either.
nonisolated protocol ObjectHeaderResponse {
    var cacheControl: String? { get }
    var contentDisposition: String? { get }
    var contentEncoding: String? { get }
    var contentLanguage: String? { get }
    var contentType: String? { get }
    var expires: String? { get }
    var metadata: [String: String]? { get }
    var websiteRedirectLocation: String? { get }
}

nonisolated extension S3.HeadObjectOutput: ObjectHeaderResponse {}
nonisolated extension S3.GetObjectOutput: ObjectHeaderResponse {}

nonisolated extension ObjectHeaders {
    /// The headers a `HeadObject` or `GetObject` response reports.
    init(_ response: some ObjectHeaderResponse) {
        self.init(contentType: response.contentType, cacheControl: response.cacheControl,
                  contentDisposition: response.contentDisposition, contentEncoding: response.contentEncoding,
                  contentLanguage: response.contentLanguage, expires: response.expires,
                  websiteRedirectLocation: response.websiteRedirectLocation, metadata: response.metadata ?? [:])
    }
}

nonisolated extension S3.PutObjectRequest {
    /// A single-request upload of `body` to `key` that carries `headers`.
    init(body: AWSHTTPBody, bucket: String, contentLength: Int64, key: String, headers: ObjectHeaders,
         storageClass: S3.StorageClass?) {
        self.init(body: body, bucket: bucket, cacheControl: headers.cacheControl,
                  contentDisposition: headers.contentDisposition, contentEncoding: headers.contentEncoding,
                  contentLanguage: headers.contentLanguage, contentLength: contentLength,
                  contentType: headers.contentType, expires: headers.expires, key: key,
                  metadata: headers.metadata, storageClass: storageClass,
                  websiteRedirectLocation: headers.websiteRedirectLocation)
    }
}

nonisolated extension S3.CreateMultipartUploadRequest {
    /// A multipart upload to `key` whose object carries `headers`.
    init(bucket: String, key: String, headers: ObjectHeaders, storageClass: S3.StorageClass?,
         tagging: String? = nil) {
        self.init(bucket: bucket, cacheControl: headers.cacheControl,
                  contentDisposition: headers.contentDisposition, contentEncoding: headers.contentEncoding,
                  contentLanguage: headers.contentLanguage, contentType: headers.contentType,
                  expires: headers.expires, key: key,
                  metadata: headers.metadata, storageClass: storageClass,
                  tagging: tagging, websiteRedirectLocation: headers.websiteRedirectLocation)
    }
}
