//
//  ObjectHeaders.swift
//  Windlass
//

import Foundation

/// The headers that describe an object rather than a request: what it is, how it's served, and
/// the metadata its owner set. A copy carries these to its destination.
nonisolated struct ObjectHeaders: Sendable, Equatable {
    /// The object's MIME type (`Content-Type`).
    var contentType: String?
    /// `Cache-Control`, if set.
    var cacheControl: String?
    /// `Content-Disposition`, if set.
    var contentDisposition: String?
    /// `Content-Encoding`, if set (e.g. "gzip").
    var contentEncoding: String?
    /// `Content-Language`, if set.
    var contentLanguage: String?
    /// The raw `Expires` header, if set.
    var expires: String?
    /// Where a static-website bucket redirects requests for the object, if set.
    var websiteRedirectLocation: String?
    /// User-defined `x-amz-meta-*` headers, keyed by name (with the prefix stripped).
    var metadata: [String: String] = [:]
}

nonisolated extension ObjectHeaders {
    /// The headers for uploading a local file: its type, guessed from the extension.
    /// - Parameter fileName: The file's name, or a key ending in one.
    init(forFileNamed fileName: String) {
        self.init(contentType: Formatters.mimeType(forPathExtension: (fileName as NSString).pathExtension))
    }
}
