//
//  CopyDestinationModel.swift
//  Windlass
//

import Foundation
import Observation

/// Drives `CopyDestinationPicker`: browses the chosen target connection (buckets, then
/// folders) through the shared session pool, holding a reference to whichever connection
/// it's showing so it reuses (and keeps open) the same client the rest of the app uses.
@Observable
final class CopyDestinationModel {
    /// The connections to choose from, as they were when the picker opened.
    let connections: [Connection]
    private(set) var selectedConnectionID: UUID?
    /// nil → listing buckets; set → listing folders within the bucket.
    private(set) var bucket: String?
    /// The member that owns `bucket` (aggregate connections), carried into the copy.
    private var bucketMemberID: UUID?
    private(set) var prefix = ""

    private let listing = DestinationListing()
    /// Buckets (when `bucket == nil`) or folders (when inside a bucket).
    var entries: [S3Item] { listing.items }
    /// Whether a load is in flight.
    var isLoading: Bool { listing.isLoading }
    /// Non-nil when the last load failed, so the UI can distinguish a real error from a
    /// genuinely empty bucket/folder.
    var loadError: String? { listing.loadError }

    private let store: ConnectionStore
    private let s3: S3Service
    /// The held session for the connection currently shown in the picker.
    private let browseSession: RetainedSession

    init(store: ConnectionStore, s3: S3Service) {
        self.store = store
        self.s3 = s3
        browseSession = RetainedSession(s3: s3)
        connections = store.connections
    }

    var selectedConnection: Connection? {
        guard let selectedConnectionID else { return nil }
        return connections.first { $0.id == selectedConnectionID }
    }

    /// The level being listed — a connection's bucket list, or a bucket's folder — or `nil`
    /// until a connection is chosen.
    var shownLocation: S3Location? {
        guard let selectedConnectionID else { return nil }
        return S3Location(connectionID: selectedConnectionID, bucket: bucket, prefix: prefix, memberID: bucketMemberID)
    }

    /// Where the picker would send items: into `entry` — a bucket or folder chosen in the list —
    /// or, with none chosen, into the folder shown. `nil` at a bucket list with no bucket
    /// chosen, since items can't be copied into the bucket list itself.
    /// - Parameter entry: The entry chosen in the list, if any.
    func destination(choosing entry: S3Item?) -> S3Location? {
        guard let shownLocation else { return nil }
        guard let entry else { return shownLocation.isBucketsRoot ? nil : shownLocation }
        return shownLocation.contents(of: entry)
    }

    func select(_ connectionID: UUID) async {
        guard let connection = store.connection(withID: connectionID) else { return }
        selectedConnectionID = connectionID
        bucket = nil
        bucketMemberID = nil
        prefix = ""
        // A connection that can't be opened — unreadable credentials, or a failed swap (which
        // has already released the previous session) — lists as empty, so the picker shows
        // its empty state.
        if let credentials = try? store.credentialSet(for: connection) {
            do {
                try await browseSession.swap(to: connection, credentials: credentials.single,
                                             memberCredentials: credentials.members)
            } catch is CancellationError {
                return // Overtaken by a newer selection, which owns the picker's state.
            } catch {}
        } else {
            await browseSession.release()
        }
        await load()
    }

    func goToBuckets() async { bucket = nil; bucketMemberID = nil; prefix = ""; await load() }
    func openBucket(_ item: S3Item) async { bucket = item.name; bucketMemberID = item.memberID; prefix = ""; await load() }
    func openFolder(_ item: S3Item) async { prefix = item.key; await load() }
    func navigate(toPrefix newPrefix: String) async { prefix = newPrefix; await load() }

    /// Goes up a level: to the enclosing folder, or from a bucket's root to the bucket list.
    func goUp() async {
        guard bucket != nil else { return }
        if prefix.isEmpty {
            await goToBuckets()
        } else {
            await navigate(toPrefix: S3Path.parentPrefix(of: prefix))
        }
    }

    /// Lists the current level — buckets when no bucket is chosen, otherwise the folders
    /// under `prefix` — into `entries`. A load superseded by a newer one publishes nothing.
    func load() async {
        guard let selectedConnectionID else { return }
        let s3 = self.s3
        let listingBuckets = bucket == nil
        let bucket = self.bucket, prefix = self.prefix, memberID = bucketMemberID
        await listing.load {
            let location = S3Location(connectionID: selectedConnectionID, bucket: bucket, prefix: prefix, memberID: memberID)
            return try await s3.list(location).items.filter { listingBuckets ? $0.kind == .bucket : $0.kind == .folder }
        }
    }

    /// Releases the session held for the connection being shown.
    func deactivate() async {
        await browseSession.release()
    }
}
