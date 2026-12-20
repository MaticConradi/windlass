//
//  S3ItemDragPayload.swift
//  Windlass
//

import Foundation
import UniformTypeIdentifiers

extension UTType {
    /// Identifier for the in-app drag of S3 items between connections (cross-remote copy).
    /// Exported in code; same-process drags match on this identifier. Also declared in the
    /// app's Info.plist (`UTExportedTypeDeclarations`, conforming to `public.data`) so the
    /// system registers it and doesn't log a missing-declaration warning.
    /// `nonisolated` so the off-main drop helpers (`FileDropSupport`) can use it.
    nonisolated static let s3ItemDrag = UTType(exportedAs: "\(AppIdentity.identifier).s3item-drag")
}

/// Payload for dragging S3 items from the browser onto another folder, bucket, breadcrumb, or
/// connection. Carries the source context plus a light descriptor of each item — enough to
/// rebuild `S3Item`s for `TransferCoordinator`'s move/copy entry points.
///
/// A drag carries the *whole selection* when the dragged row is part of it, so one payload can
/// describe many items. The table may hand a drop one provider per selected row, each with an
/// identical payload, so drop handlers merge with `union(of:)` rather than taking the first.
///
/// Encoded as JSON by `ObjectDragProvider` and decoded by the drop delegate; it never leaves
/// the process (the type is registered with `.ownProcess` visibility).
nonisolated struct S3ItemDragPayload: Codable, Sendable, Equatable {
    struct Item: Codable, Sendable, Hashable {
        var kind: S3ItemKind
        var name: String
        var key: String
        /// An object's size, so a copy started from the drop can plan its temp space.
        var size: Int64?
        /// An object's storage class, so a copy or move started from the drop keeps it.
        var storageClass: String?
    }

    var connectionID: UUID
    var bucket: String
    var memberID: UUID?
    /// The folder the drag started in, so a target can recognize a drop back into it as a no-op.
    var sourcePrefix: String
    var items: [Item]

    init(connectionID: UUID, bucket: String, memberID: UUID?, sourcePrefix: String, items: [S3Item]) {
        self.connectionID = connectionID
        self.bucket = bucket
        self.memberID = memberID
        self.sourcePrefix = sourcePrefix
        self.items = items.map { Item(kind: $0.kind, name: $0.name, key: $0.key, size: $0.size,
                                      storageClass: $0.storageClass) }
    }

    /// Rebuilds `S3Item`s for the transfer, attaching the payload's bucket and member.
    var s3Items: [S3Item] {
        items.map { S3Item(kind: $0.kind, name: $0.name, key: $0.key, bucket: bucket, memberID: memberID,
                           size: $0.size, storageClass: $0.storageClass) }
    }

    /// The source location the drag originated from.
    var sourceLocation: S3Location {
        S3Location(connectionID: connectionID, bucket: bucket.isEmpty ? nil : bucket,
                   prefix: sourcePrefix, memberID: memberID)
    }

    /// Merges payloads decoded from a drop's providers into one, dropping repeated items.
    ///
    /// A multi-row drag can deliver the same payload once per selected row, and nothing
    /// guarantees a drop won't mix providers from different sources — so payloads that
    /// disagree on their origin are dropped rather than silently merged into a transfer
    /// that would read from the wrong bucket.
    static func union(of payloads: [S3ItemDragPayload]) -> S3ItemDragPayload? {
        guard let first = payloads.first else { return nil }
        // Whole items, not keys: every bucket row's key is "", so deduping on the key alone
        // would collapse a drag of several buckets to the first.
        var seen = Set<Item>()
        var merged: [Item] = []
        for payload in payloads
        where payload.connectionID == first.connectionID
            && payload.bucket == first.bucket
            && payload.memberID == first.memberID {
            for item in payload.items where seen.insert(item).inserted {
                merged.append(item)
            }
        }
        guard !merged.isEmpty else { return nil }
        var result = first
        result.items = merged
        return result
    }
}
