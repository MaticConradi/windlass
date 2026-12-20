//
//  TransferRefreshCoordinator.swift
//  Windlass
//

import Foundation

/// The post-transfer refresh policy: when an operation finishes, drops the cached listings it
/// may have made stale, then reports where it wrote, so the windows showing any of those
/// locations can refresh.
final class TransferRefreshCoordinator {
    private let s3: S3Service
    private let notify: ([S3Location]) -> Void

    /// - Parameters:
    ///   - s3: The service whose cached listings an operation can make stale.
    ///   - transfers: The coordinator whose finished operations to follow.
    ///   - notify: Receives where each operation wrote or removed objects, once their cached
    ///     listings are gone.
    init(s3: S3Service, transfers: TransferCoordinator, notify: @escaping ([S3Location]) -> Void) {
        self.s3 = s3
        self.notify = notify
        transfers.onChange = { [weak self] locations in
            self?.refresh(after: locations)
        }
    }

    /// Drops every cached listing on the connections `locations` belong to, then reports them.
    ///
    /// The whole connection rather than just `locations`: a delete or move reaches into the
    /// folders nested under them, and an upload or copy can merge a folder into an existing one
    /// whose own listing was cached.
    /// - Parameter locations: Where the operation wrote or removed objects.
    private func refresh(after locations: [S3Location]) {
        Task {
            for connectionID in Set(locations.map(\.connectionID)) {
                await s3.invalidateAll(connectionID: connectionID)
            }
            notify(locations)
        }
    }
}
