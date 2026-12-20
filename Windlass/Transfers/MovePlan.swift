//
//  MovePlan.swift
//  Windlass
//

import Foundation

/// The write plan for a batch of same-bucket moves.
///
/// Sources that are also destinations in the same batch (swaps, shuffles, X→B/B→Y chains)
/// are snapshotted to unique temp keys first, so a copy can never clobber a source that has
/// not been copied yet. The final delete removes only sources that are not themselves
/// destinations — a key that is both now holds moved content and must survive — plus the
/// snapshots. When no source is also a destination this reduces to a plain copy-then-delete.
nonisolated struct MovePlan: Equatable, Sendable {
    /// One copy to perform, its source already rewritten to read from a snapshot where the
    /// original was going to be overwritten.
    struct Copy: Equatable, Sendable {
        let source: String
        let destination: String
    }

    /// Original source key → temp key, for sources that are also destinations in this batch.
    let snapshots: [String: String]
    /// The copies to perform, in the input order, so the same pairs always give the same plan.
    /// None reads a key another one writes, so they can run in any order — or all at once —
    /// once every snapshot exists.
    let copies: [Copy]
    /// The keys to delete once every copy has succeeded: sources that are not destinations,
    /// plus every snapshot temp.
    let deletions: Set<String>
    /// Snapshot temp key → the source it holds a copy of.
    private let originals: [String: String]

    /// Builds the plan for `pairs`.
    /// - Parameters:
    ///   - pairs: The `(source, destination)` moves, in the order they should be applied.
    ///   - tempKey: Supplies the temp key for a source that must be snapshotted. Injected so
    ///     plans are deterministic under test.
    init(pairs: [(source: String, destination: String)], tempKey: (String) -> String) {
        let sources = Set(pairs.map(\.source))
        let destinations = Set(pairs.map(\.destination))
        let shared = sources.intersection(destinations)

        var snapshots: [String: String] = [:]
        for key in shared { snapshots[key] = tempKey(key) }
        self.snapshots = snapshots
        self.originals = Dictionary(snapshots.map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first })

        self.copies = pairs.map { pair in
            Copy(source: snapshots[pair.source] ?? pair.source, destination: pair.destination)
        }

        self.deletions = sources.subtracting(destinations).union(snapshots.values)
    }

    /// The source key a copy reads on behalf of: the original behind a snapshot, or `source`
    /// itself. What a copy keeps from its source — its storage class — belongs to that key.
    /// - Parameter source: A copy's `source`.
    /// - Returns: The key of the object being moved.
    func original(of source: String) -> String {
        originals[source] ?? source
    }
}
