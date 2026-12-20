//
//  MovePlanTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

/// Batches of each shape a move can take, as `(source, destination)` pairs.
private nonisolated let moveShapes: [[(String, String)]] = [
    [("a", "x"), ("b", "y")],                         // disjoint
    [("a", "b"), ("b", "a")],                         // swap
    [("a", "b"), ("b", "c"), ("c", "a")],             // rotation
    [("x", "b"), ("b", "y")],                         // chain
    [("x", "b"), ("b", "y"), ("p", "q"), ("q", "p")], // a chain beside a swap
]

struct MovePlanTests {
    /// A deterministic temp-key generator, so plans can be compared exactly.
    private func temp(_ key: String) -> String { "\(key).tmp" }

    @Test func aDisjointMoveIsPlainCopyThenDelete() {
        let plan = MovePlan(pairs: [("a", "x"), ("b", "y")], tempKey: temp)

        // No source is a destination, so nothing needs snapshotting.
        #expect(plan.snapshots.isEmpty)
        #expect(plan.copies == [.init(source: "a", destination: "x"),
                                .init(source: "b", destination: "y")])
        #expect(plan.deletions == ["a", "b"])
    }

    @Test func aTwoKeySwapSnapshotsBothSources() {
        let plan = MovePlan(pairs: [("a", "b"), ("b", "a")], tempKey: temp)

        // Both keys are source and destination, so both are snapshotted and both copies
        // read from the snapshot — neither write can clobber the other's original.
        #expect(plan.snapshots == ["a": "a.tmp", "b": "b.tmp"])
        #expect(plan.copies == [.init(source: "a.tmp", destination: "b"),
                                .init(source: "b.tmp", destination: "a")])
        // a and b are both destinations, so only the temps are deleted.
        #expect(plan.deletions == ["a.tmp", "b.tmp"])
    }

    @Test func aThreeKeyRotationSnapshotsEveryKey() {
        let plan = MovePlan(pairs: [("a", "b"), ("b", "c"), ("c", "a")], tempKey: temp)

        #expect(plan.snapshots == ["a": "a.tmp", "b": "b.tmp", "c": "c.tmp"])
        #expect(plan.copies == [.init(source: "a.tmp", destination: "b"),
                                .init(source: "b.tmp", destination: "c"),
                                .init(source: "c.tmp", destination: "a")])
        #expect(plan.deletions == ["a.tmp", "b.tmp", "c.tmp"])
    }

    @Test func aChainSnapshotsOnlyTheSharedKey() {
        // X→B, B→Y: B is both a destination (of X) and a source (of Y), so only B is
        // snapshotted, and Y reads B's original content rather than X's overwrite.
        let plan = MovePlan(pairs: [("x", "b"), ("b", "y")], tempKey: temp)

        #expect(plan.snapshots == ["b": "b.tmp"])
        #expect(plan.copies == [.init(source: "x", destination: "b"),
                                .init(source: "b.tmp", destination: "y")])
        // x is not a destination → deleted; b is a destination → kept; b.tmp → deleted.
        #expect(plan.deletions == ["x", "b.tmp"])
    }

    // `TransferEngine.movePairs` runs each phase's requests concurrently, which is only safe
    // while no request in a phase reads a key another one in that phase writes.
    @Test(arguments: moveShapes)
    func noRequestInAPhaseReadsWhatAnotherWrites(pairs: [(String, String)]) {
        let plan = MovePlan(pairs: pairs.map { (source: $0.0, destination: $0.1) }, tempKey: temp)

        #expect(Set(plan.snapshots.keys).isDisjoint(with: plan.snapshots.values))
        #expect(Set(plan.copies.map(\.source)).isDisjoint(with: plan.copies.map(\.destination)))
    }

    // A copy keeps what belongs to the object it moves — its storage class — so a copy that
    // reads a snapshot must still lead back to the source behind it.
    @Test(arguments: moveShapes)
    func everyCopyLeadsBackToTheSourceItMoves(pairs: [(String, String)]) {
        let plan = MovePlan(pairs: pairs.map { (source: $0.0, destination: $0.1) }, tempKey: temp)

        #expect(plan.copies.map { plan.original(of: $0.source) } == pairs.map { $0.0 })
    }

    @Test func copiesPreserveInputOrder() {
        // The same pairs must always give the same plan.
        let plan = MovePlan(pairs: [("a", "1"), ("b", "2"), ("c", "3")], tempKey: temp)

        #expect(plan.copies.map(\.destination) == ["1", "2", "3"])
    }

    @Test func aFolderRenameMovesEveryKeyWithNoSnapshots() {
        let pairs = (0..<100).map { (source: "old/\($0)", destination: "new/\($0)") }
        let plan = MovePlan(pairs: pairs, tempKey: temp)

        #expect(plan.snapshots.isEmpty)
        #expect(plan.copies.count == 100)
        #expect(plan.deletions.count == 100)
        #expect(plan.deletions.contains("old/0"))
        #expect(!plan.deletions.contains("new/0"))
    }
}
