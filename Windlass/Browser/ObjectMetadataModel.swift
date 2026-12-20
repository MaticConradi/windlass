//
//  ObjectMetadataModel.swift
//  Windlass
//

import Foundation
import Observation

/// Loads on-demand extended object metadata (`headObject`) for the inspector.
@Observable
final class ObjectMetadataModel {
    private(set) var metadata: ObjectMetadata?
    /// A user-facing message when the last fetch failed; `nil` otherwise.
    private(set) var error: String?

    /// Fetches extended metadata for `item`, clearing any prior result first. Only
    /// objects carry extended metadata; folders and buckets clear the state and return.
    /// - Parameters:
    ///   - item: The selected item.
    ///   - connectionID: The connection the item belongs to.
    ///   - memberID: The location's owning member, used when the item lacks its own.
    ///   - s3: The shared S3 service.
    func load(_ item: S3Item, connectionID: UUID?, memberID: UUID?, using s3: S3Service) async {
        metadata = nil
        error = nil
        guard item.kind == .object, let bucket = item.bucket, let connectionID else { return }
        do {
            metadata = try await s3.metadata(connectionID: connectionID, bucket: bucket, key: item.key,
                                             memberID: item.memberID ?? memberID)
        } catch is CancellationError {
            // Superseded by the load for a newly-selected row, which owns the state.
        } catch {
            self.error = "Couldn’t load extended metadata: \(S3Error.message(for: error))"
        }
    }
}
