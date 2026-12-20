//
//  MoveDestinationModel.swift
//  Windlass
//

import Foundation
import Observation

/// Lists the subfolders of a location within one bucket for `MoveSheet`, tracking the
/// browsed prefix and load state. Uses the browser's already-active session (no
/// retain/release of its own).
@Observable
final class MoveDestinationModel {
    /// The prefix currently being browsed ("" for the bucket root).
    var prefix = ""

    private let listing = DestinationListing()
    /// The subfolders under the current `prefix`.
    var folders: [S3Item] { listing.items }
    /// Whether a load is in flight.
    var isLoading: Bool { listing.isLoading }
    /// Non-nil when the last load failed, so the UI can tell an error from an empty folder.
    var loadError: String? { listing.loadError }

    /// Loads the subfolders under the current `prefix`.
    /// - Parameters:
    ///   - bucket: The bucket being browsed.
    ///   - connectionID: The active connection.
    ///   - memberID: The owning member for an aggregate connection, if any.
    ///   - s3: The shared S3 service.
    func load(bucket: String, connectionID: UUID, memberID: UUID?, using s3: S3Service) async {
        let prefix = self.prefix
        await listing.load {
            let location = S3Location(connectionID: connectionID, bucket: bucket, prefix: prefix, memberID: memberID)
            return try await s3.list(location).items.filter { $0.kind == .folder }
        }
    }
}
