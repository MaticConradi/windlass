//
//  S3Listing.swift
//  Windlass
//

import Foundation

/// The result of listing a location: the items plus an optional non-fatal notice
/// (e.g. "couldn't list all buckets — showing your configured bucket").
nonisolated struct S3Listing: Sendable {
    var items: [S3Item]
    var notice: String?
}

/// The object keys found under a prefix, and whether that set covers the whole prefix.
nonisolated struct KeyListing: Sendable {
    /// The keys found.
    let keys: Set<String>
    /// The size in bytes of each object the provider reported a size for, by key.
    let sizes: [String: Int64]
    /// The storage class of each object the provider reported one for, by key.
    let storageClasses: [String: String]
    /// Whether `keys` covers the entire prefix. `false` when the provider reported more
    /// results but returned no continuation token to fetch them with.
    let isComplete: Bool

    init(keys: Set<String>, sizes: [String: Int64] = [:], storageClasses: [String: String] = [:],
         isComplete: Bool) {
        self.keys = keys
        self.sizes = sizes
        self.storageClasses = storageClasses
        self.isComplete = isComplete
    }

    /// The keys, refusing to answer with a partial set.
    ///
    /// Operations that write or delete based on a listing must not run on a partial
    /// view: a truncated subtree makes a delete report success while leaving objects
    /// behind, and makes a move delete sources it never copied.
    /// - Parameter operation: How the attempted operation is described to the user.
    /// - Returns: The complete key set.
    /// - Throws: `S3Error.partialListing` when the listing was truncated.
    func requireComplete(for operation: String) throws -> Set<String> {
        guard isComplete else { throw S3Error.partialListing(operation: operation) }
        return keys
    }
}
