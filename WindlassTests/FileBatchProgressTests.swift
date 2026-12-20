//
//  FileBatchProgressTests.swift
//  WindlassTests
//

import Foundation
import os
import Testing
@testable import Windlass

struct FileBatchProgressTests {
    /// Every report, in the order it was made.
    private nonisolated final class Reports: Sendable {
        private let entries = OSAllocatedUnfairLock(initialState: [TransferProgress]())

        var all: [TransferProgress] { entries.withLock { $0 } }
        var last: TransferProgress? { all.last }

        func record(_ progress: TransferProgress) {
            entries.withLock { $0.append(progress) }
        }
    }

    @Test func progressIsWeightedByBytes() {
        let reports = Reports()
        let progress = FileBatchProgress(sizes: [900, 100], verb: "Downloaded") { reports.record($0) }

        progress.finish(1)
        #expect(reports.last?.fraction == 0.1)
        progress.advance(0, to: 0.5)
        #expect(reports.last?.fraction == 0.55)
        progress.finish(0)
        #expect(reports.last?.fraction == 1)
    }

    @Test func theDetailCountsFinishedFiles() {
        let reports = Reports()
        let progress = FileBatchProgress(sizes: [10, 10, 10], verb: "Downloaded") { reports.record($0) }

        progress.advance(0, to: 0.5)
        #expect(reports.last?.detail == "Downloaded 0 of 3 files")
        progress.finish(0)
        #expect(reports.last?.detail == "Downloaded 1 of 3 files")
    }

    @Test func skippedFilesCountAsDoneAndAreNamedInTheDetail() {
        let reports = Reports()
        let progress = FileBatchProgress(sizes: [10, 10], verb: "Uploaded") { reports.record($0) }

        progress.finish(0)
        progress.skip(1)

        #expect(reports.last?.fraction == 1)
        #expect(reports.last?.detail == "Uploaded 1 of 2 files (1 skipped)")
        #expect(progress.skipped == 1)
    }

    @Test func aFileThatRestartsDoesNotPullTheBarBack() {
        let reports = Reports()
        let progress = FileBatchProgress(sizes: [100], verb: "Downloaded") { reports.record($0) }

        progress.advance(0, to: 0.6)
        progress.advance(0, to: 0.1)

        #expect(reports.all.map(\.fraction) == [0.6])
    }

    @Test func aBatchOfEmptyFilesMovesByFiles() {
        let reports = Reports()
        let progress = FileBatchProgress(sizes: [0, 0, 0, 0], verb: "Downloaded") { reports.record($0) }

        progress.finish(0)
        #expect(reports.last?.fraction == 0.25)
        progress.finish(1)
        progress.finish(2)
        progress.finish(3)
        #expect(reports.last?.fraction == 1)
    }

    @Test func concurrentUpdatesReachTheSinkInOrder() async {
        let reports = Reports()
        let files = 40
        let progress = FileBatchProgress(sizes: (0..<files).map { Int64($0 * 1000 + 1) },
                                         verb: "Downloaded") { reports.record($0) }

        await withTaskGroup(of: Void.self) { group in
            for file in 0..<files {
                group.addTask {
                    for step in 1...10 { progress.advance(file, to: Double(step) / 10) }
                    progress.finish(file)
                }
            }
        }

        let fractions = reports.all.map(\.fraction)
        #expect(fractions == fractions.sorted())
        #expect(reports.last?.fraction == 1)
        #expect(reports.last?.detail == "Downloaded \(files) of \(files) files")
    }
}
