//
//  ObjectMetadata.swift
//  Windlass
//

import Foundation

/// Extended object metadata fetched on demand via `headObject` (the listing only
/// carries size/date/etag/storage-class).
nonisolated struct ObjectMetadata: Sendable, Equatable {
    /// The headers describing the object: its type, encoding, user metadata, and the rest.
    var headers: ObjectHeaders
    /// The object's size in bytes.
    var contentLength: Int64?
    /// The object's entity tag, quotes included as the server returns them.
    var eTag: String?
    /// When the object was last modified.
    var lastModified: Date?
    /// The storage tier the object is held in (e.g. "STANDARD", "GLACIER").
    var storageClass: String?
}
