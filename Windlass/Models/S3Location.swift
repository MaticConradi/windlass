//
//  S3Location.swift
//  Windlass
//

import Foundation

/// An addressable position within a connection: the buckets root (`bucket == nil`),
/// a bucket root (`prefix == ""`), or a folder prefix inside a bucket.
nonisolated struct S3Location: Hashable, Sendable {
    /// The connection this location belongs to.
    let connectionID: UUID
    /// The bucket being browsed, or `nil` at the buckets root.
    var bucket: String?
    /// Always "" (bucket/buckets root) or a value ending in "/".
    var prefix: String
    /// For aggregate connections, the id of the member (region/endpoint) that owns
    /// `bucket` — disambiguates same-named buckets across members and routes object
    /// operations. `nil` at the buckets root and for non-aggregate connections.
    var memberID: UUID?

    init(connectionID: UUID, bucket: String? = nil, prefix: String = "", memberID: UUID? = nil) {
        self.connectionID = connectionID
        self.bucket = bucket
        self.prefix = prefix
        self.memberID = memberID
    }

    /// True at the top level where buckets (not objects) are listed.
    var isBucketsRoot: Bool { bucket == nil }

    /// True at a bucket's own root (no folder prefix).
    var isBucketRoot: Bool { bucket != nil && prefix.isEmpty }

    /// The bucket and folders, as a path to show the user: "photos › trips › 2026". Empty at
    /// the buckets root.
    var displayPath: String {
        ([bucket].compactMap { $0 } + S3Path.breadcrumbs(forPrefix: prefix).map(\.name))
            .joined(separator: " › ")
    }

    /// Navigates into a child folder of the current location (same bucket/member).
    func descending(intoFolderPrefix childPrefix: String) -> S3Location {
        S3Location(connectionID: connectionID, bucket: bucket, prefix: childPrefix, memberID: memberID)
    }

    /// Navigates into a bucket from the buckets root, carrying the owning member.
    func descending(intoBucket name: String, memberID: UUID? = nil) -> S3Location {
        S3Location(connectionID: connectionID, bucket: name, prefix: "", memberID: memberID)
    }

    /// Where the contents of `item` — a bucket or folder row listed at this location — live, or
    /// `nil` for an object, which holds none.
    func contents(of item: S3Item) -> S3Location? {
        switch item.kind {
        case .bucket: descending(intoBucket: item.name, memberID: item.memberID)
        case .folder: descending(intoFolderPrefix: item.key)
        case .object: nil
        }
    }

    /// Whether `items`, listed at `source`, can be copied or moved here at all — the one rule
    /// every way of choosing a destination applies, whether a drop or a picker.
    ///
    /// The destination must be inside a bucket, as the bucket list itself holds no objects; and
    /// it can't be where the items already are, nor inside a folder being sent, nor a bucket being
    /// sent. Each of those would at best do nothing — and as a move, copy items onto themselves
    /// and then delete them.
    /// - Parameters:
    ///   - items: The objects, folders, and/or buckets being sent.
    ///   - source: Where they are listed.
    /// - Returns: `true` when they can land here.
    func canReceive(_ items: [S3Item], from source: S3Location) -> Bool {
        guard let bucket, !bucket.isEmpty, !items.isEmpty else { return false }
        let sameBucket = source.connectionID == connectionID && source.memberID == memberID
            && source.bucket == bucket

        for item in items {
            switch item.kind {
            case .bucket:
                // A bucket's contents can be poured into a folder, but not into itself. Matched on
                // the connection alone, deliberately: buckets are tagged with the aggregate member
                // they came from while a drag carries one member for all its items, so requiring
                // member equality here would let a bucket be poured into itself — copying every
                // object onto its own key and, for a move, deleting the lot.
                if source.connectionID == connectionID && item.name == bucket { return false }
            case .folder:
                // Into itself, or into anything nested inside itself.
                if sameBucket && prefix.hasPrefix(item.key) { return false }
            case .object:
                break
            }
        }

        // Back into the folder the items already live in.
        return !(sameBucket && prefix == source.prefix)
    }

    /// Whether `other` is this location or lies beneath it: on the same connection and — unless
    /// this is the buckets root, which spans the whole connection — in the same bucket and
    /// member, at this prefix or deeper.
    func contains(_ other: S3Location) -> Bool {
        guard connectionID == other.connectionID else { return false }
        guard let bucket else { return true }
        return bucket == other.bucket && memberID == other.memberID && other.prefix.hasPrefix(prefix)
    }

    /// The parent location, or nil if already at the buckets root.
    var parent: S3Location? {
        guard let bucket else { return nil }              // already at buckets root
        if prefix.isEmpty {
            // Up to the buckets list — the member affinity no longer applies.
            return S3Location(connectionID: connectionID, bucket: nil, prefix: "", memberID: nil)
        }
        return S3Location(connectionID: connectionID, bucket: bucket,
                          prefix: S3Path.parentPrefix(of: prefix), memberID: memberID)
    }
}
