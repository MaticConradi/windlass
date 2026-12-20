//
//  S3Item.swift
//  Windlass
//

import Foundation

nonisolated enum S3ItemKind: String, Codable, Sendable, Hashable {
    case bucket
    case folder
    case object
}

/// A unified node in the browser: a bucket, a synthesized folder (S3 common
/// prefix), or an object. `nonisolated` + `Sendable` so it crosses freely from
/// the off-main S3 service to the UI.
nonisolated struct S3Item: Identifiable, Sendable, Hashable {
    /// A collision-proof identity. Bucket names and keys can legally contain any
    /// delimiter, so fields are length-prefixed (`<len>:<value>`) rather than joined by
    /// a separator that could appear inside a value and alias two distinct items.
    ///
    /// Stored, not computed: SwiftUI reads it for every row on every diff and selection
    /// change, and the item is immutable, so it is built once in `init`.
    let id: String
    /// Whether this node is a bucket, a synthesized folder, or an object.
    let kind: S3ItemKind
    /// Display leaf name (folder trailing "/" stripped).
    let name: String
    /// Full object key, or a prefix ending in "/" for folders, "" for buckets.
    let key: String
    /// Owning bucket; nil only for a bucket node itself.
    let bucket: String?
    /// For aggregate connections, the id of the member (region/endpoint) this item
    /// belongs to. `nil` for non-aggregate connections.
    let memberID: UUID?
    /// The object's size in bytes; `nil` for folders and buckets.
    let size: Int64?
    /// When the object was last modified; `nil` for folders and buckets.
    let lastModified: Date?
    /// The object's entity tag; `nil` for folders and buckets.
    let eTag: String?
    /// The object's storage tier; `nil` for folders and buckets.
    let storageClass: String?

    /// Whether this node holds other items — a bucket or a folder — rather than being an object.
    var isContainer: Bool { kind != .object }

    /// A human-readable description of the item's type: "Bucket", "Folder", or, for an
    /// object, its uppercased file extension plus "file" (e.g. "PNG file"), or "File" when
    /// it has no extension.
    var typeDescription: String {
        switch kind {
        case .bucket: return "Bucket"
        case .folder: return "Folder"
        case .object:
            let ext = (name as NSString).pathExtension
            return ext.isEmpty ? "File" : "\(ext.uppercased()) file"
        }
    }

    /// The `s3://` URI for this node: `s3://<bucket>` for a bucket, otherwise
    /// `s3://<bucket>/<key>`.
    var s3URI: String {
        switch kind {
        case .bucket: return "s3://\(name)"
        case .folder, .object: return "s3://\(bucket ?? "")/\(key)"
        }
    }

    init(
        kind: S3ItemKind,
        name: String,
        key: String,
        bucket: String?,
        memberID: UUID? = nil,
        size: Int64? = nil,
        lastModified: Date? = nil,
        eTag: String? = nil,
        storageClass: String? = nil
    ) {
        self.kind = kind
        self.name = name
        self.key = key
        self.bucket = bucket
        self.memberID = memberID
        self.size = size
        self.lastModified = lastModified
        self.eTag = eTag
        self.storageClass = storageClass
        self.id = Self.identity(kind: kind, memberID: memberID, bucket: bucket, key: key)
    }

    private static func identity(kind: S3ItemKind, memberID: UUID?, bucket: String?, key: String) -> String {
        func field(_ value: String) -> String { "\(value.utf8.count):\(value)" }
        let member = memberID.map { field($0.uuidString) } ?? "0:"
        return field(kind.rawValue) + member + field(bucket ?? "") + field(key)
    }
}

/// Non-optional, `Comparable` sort keys, so `TableColumn(value:)` can drive sorting on
/// columns whose underlying values are optional.
nonisolated extension S3Item {
    /// The size in bytes, with -1 standing in for the sizeless rows (folders and buckets).
    var sortSize: Int64 { size ?? -1 }

    /// The modification date, with the distant past standing in when unknown.
    var sortDate: Date { lastModified ?? .distantPast }
}
