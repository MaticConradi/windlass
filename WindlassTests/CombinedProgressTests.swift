//
//  CombinedProgressTests.swift
//  WindlassTests
//

import Foundation
import os
import Testing
@testable import Windlass

struct CombinedProgressTests {
    /// Every report, in the order it was made.
    private nonisolated final class Reports: Sendable {
        private let entries = OSAllocatedUnfairLock(initialState: [(fraction: Double, finished: Int)]())

        var all: [(fraction: Double, finished: Int)] { entries.withLock { $0 } }
        var last: (fraction: Double, finished: Int)? { all.last }

        func record(_ fraction: Double, _ finished: Int) {
            entries.withLock { $0.append((fraction, finished)) }
        }
    }

    @Test func finishedItemsCountWhole() {
        let reports = Reports()
        let progress = CombinedProgress(total: 4) { reports.record($0, $1) }

        progress.finish(0)
        progress.finish(1)

        #expect(reports.last?.fraction == 0.5)
        #expect(reports.last?.finished == 2)
    }

    @Test func runningItemsCountByHowFarAlongTheyAre() {
        let reports = Reports()
        let progress = CombinedProgress(total: 2) { reports.record($0, $1) }

        progress.advance(0, to: 0.5)
        #expect(reports.last?.fraction == 0.25)
        progress.advance(1, to: 0.5)
        #expect(reports.last?.fraction == 0.5)
        // Finishing swaps an item's partial share for a whole one.
        progress.finish(0)
        #expect(reports.last?.fraction == 0.75)
        #expect(reports.last?.finished == 1)
    }

    @Test func anItemsOwnFractionNeverStepsBack() {
        let reports = Reports()
        let progress = CombinedProgress(total: 1) { reports.record($0, $1) }

        progress.advance(0, to: 0.6)
        progress.advance(0, to: 0.3)   // e.g. a copy retried the long way after a partial attempt

        #expect(reports.last?.fraction == 0.6)
    }

    @Test func fractionsStayWithinZeroAndOne() {
        let reports = Reports()
        let progress = CombinedProgress(total: 1) { reports.record($0, $1) }

        progress.advance(0, to: 1.5)
        #expect(reports.last?.fraction == 1)
        progress.finish(0)
        #expect(reports.last?.fraction == 1)
    }

    @Test func concurrentUpdatesReachTheSinkInOrder() async {
        let reports = Reports()
        let items = 40
        let progress = CombinedProgress(total: items) { reports.record($0, $1) }

        await withTaskGroup(of: Void.self) { group in
            for item in 0..<items {
                group.addTask {
                    for step in 1...10 { progress.advance(item, to: Double(step) / 10) }
                    progress.finish(item)
                }
            }
        }

        let fractions = reports.all.map(\.fraction)
        #expect(fractions == fractions.sorted())
        #expect(reports.last?.fraction == 1)
        #expect(reports.last?.finished == items)
    }
}
