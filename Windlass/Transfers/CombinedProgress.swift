//
//  CombinedProgress.swift
//  Windlass
//

import os

/// One progress line for items worked on side by side: every finished item counts whole, and
/// every running one by how far along it says it is.
///
/// Updates come from whichever tasks are doing the work, so each is folded in and reported while
/// holding a lock. Reports therefore reach the sink in the order they were made, and the overall
/// fraction never steps back — nor does an item's own, should it report out of order.
nonisolated struct CombinedProgress: Sendable {
    /// Progress is kept in millionths of an item so that sums are exact: floating-point sums
    /// taken in a different order — a dictionary's order shifts as it changes — can come out a
    /// hair lower, and the overall fraction must never step back.
    private static let unitsPerItem = 1_000_000

    private struct State {
        var finished = 0
        /// How far along each running item is, in millionths.
        var running: [Int: Int] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let total: Int
    private let report: @Sendable (_ fraction: Double, _ finished: Int) -> Void

    /// - Parameters:
    ///   - total: How many items there are.
    ///   - report: Receives the overall fraction (0...1) and the number of items finished, after
    ///     every update. Called with the lock held, so it must neither block nor update this
    ///     progress.
    init(total: Int, report: @escaping @Sendable (_ fraction: Double, _ finished: Int) -> Void) {
        self.total = total
        self.report = report
    }

    /// Records that `item` is `fraction` (0...1) of the way through. A value below one it has
    /// already reported is ignored.
    func advance(_ item: Int, to fraction: Double) {
        let units = Int((min(max(fraction, 0), 1) * Double(Self.unitsPerItem)).rounded(.down))
        state.withLock { state in
            state.running[item] = max(state.running[item] ?? 0, units)
            emit(state)
        }
    }

    /// Records that `item` is done.
    func finish(_ item: Int) {
        state.withLock { state in
            state.running[item] = nil
            state.finished += 1
            emit(state)
        }
    }

    private func emit(_ state: State) {
        let done = state.finished * Self.unitsPerItem + state.running.values.reduce(0, +)
        report(total > 0 ? min(1, Double(done) / Double(total * Self.unitsPerItem)) : 1, state.finished)
    }
}
