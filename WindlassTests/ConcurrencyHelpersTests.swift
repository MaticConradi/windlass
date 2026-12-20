//
//  ConcurrencyHelpersTests.swift
//  WindlassTests
//

import Foundation
import os
import Testing
@testable import Windlass

struct ConcurrencyHelpersTests {

    @Test func processesEveryItemExactlyOnce() async throws {
        let seen = OSAllocatedUnfairLock(initialState: [Int]())
        try await withBoundedTaskGroup(limit: 3, items: Array(1...20)) { n in
            seen.withLock { $0.append(n) }
        }
        #expect(seen.withLock { $0.sorted() } == Array(1...20))
    }

    @Test func neverExceedsTheConcurrencyLimit() async throws {
        struct Counter { var current = 0; var peak = 0 }
        let state = OSAllocatedUnfairLock(initialState: Counter())
        try await withBoundedTaskGroup(limit: 4, items: Array(1...50)) { _ in
            state.withLock { $0.current += 1; $0.peak = Swift.max($0.peak, $0.current) }
            try? await Task.sleep(for: .milliseconds(2))
            state.withLock { $0.current -= 1 }
        }
        #expect(state.withLock { $0.peak } <= 4)
    }

    @Test func propagatesTheFirstError() async {
        struct Boom: Error {}
        await #expect(throws: Boom.self) {
            try await withBoundedTaskGroup(limit: 2, items: Array(1...10)) { n in
                if n == 5 { throw Boom() }
            }
        }
    }

    @Test func doesNothingForAnEmptySequence() async throws {
        try await withBoundedTaskGroup(limit: 3, items: [Int]()) { _ in
            Issue.record("operation should not run for an empty sequence")
        }
    }

    @Test func clampsALimitBelowOne() async throws {
        // A limit of 0 must still make progress rather than stall on an empty window.
        let seen = OSAllocatedUnfairLock(initialState: 0)
        try await withBoundedTaskGroup(limit: 0, items: Array(1...5)) { _ in
            seen.withLock { $0 += 1 }
        }
        #expect(seen.withLock { $0 } == 5)
    }

    @Test func everyResultReachesOnResultOnce() async throws {
        // A plain local array: `onResult` runs in this task, one result at a time, so tallying
        // into local state needs no lock.
        var results: [Int] = []

        try await withBoundedTaskGroup(limit: 4, items: Array(1...20)) { n in
            n * 2
        } onResult: { results.append($0) }

        #expect(results.sorted() == (1...20).map { $0 * 2 })
    }

    @Test func aThrowingOperationProducesNoResult() async {
        struct Boom: Error {}
        var results: [Int] = []

        // One at a time, so the operation after the failure is never started.
        await #expect(throws: Boom.self) {
            try await withBoundedTaskGroup(limit: 1, items: [1, 2, 3]) { n in
                if n == 2 { throw Boom() }
                return n
            } onResult: { results.append($0) }
        }

        #expect(results == [1])
    }

    // MARK: Weighted admission

    @Test func neverExceedsTheWeightLimit() async throws {
        struct Load { var weight: Int64 = 0; var peak: Int64 = 0 }
        let load = OSAllocatedUnfairLock(initialState: Load())

        // Weights of 3 against a limit of 7: two fit at once, a third never does.
        try await withBoundedTaskGroup(limit: 10, weightLimit: 7, weight: { $0 }, items: Array(repeating: Int64(3), count: 20)) { weight in
            load.withLock { $0.weight += weight; $0.peak = Swift.max($0.peak, $0.weight) }
            try? await Task.sleep(for: .milliseconds(2))
            load.withLock { $0.weight -= weight }
        }

        #expect(load.withLock { $0.peak } == 6)
    }

    @Test func anElementHeavierThanTheLimitRunsAlone() async throws {
        struct Log { var running = 0; var heavyRunning = false; var overlapped = false }
        let log = OSAllocatedUnfairLock(initialState: Log())

        // The middle element alone outweighs the limit; an unknown size is weighed the same way.
        let weights: [Int64] = [1, 1, 100, 1, 1, .max, 1]
        try await withBoundedTaskGroup(limit: 10, weightLimit: 10, weight: { $0 }, items: weights) { weight in
            let heavy = weight > 10
            log.withLock { state in
                state.running += 1
                if heavy ? state.running > 1 : state.heavyRunning { state.overlapped = true }
                if heavy { state.heavyRunning = true }
            }
            try? await Task.sleep(for: .milliseconds(5))
            log.withLock { state in
                state.running -= 1
                if heavy { state.heavyRunning = false }
            }
        }

        #expect(!log.withLock { $0.overlapped })
    }

    @Test func weightlessElementsAreBoundOnlyByTheLimit() async throws {
        let peak = OSAllocatedUnfairLock(initialState: (current: 0, peak: 0))

        try await withBoundedTaskGroup(limit: 3, weightLimit: 0, weight: { _ in 0 }, items: Array(1...30)) { _ in
            peak.withLock { $0.current += 1; $0.peak = Swift.max($0.peak, $0.current) }
            try? await Task.sleep(for: .milliseconds(2))
            peak.withLock { $0.current -= 1 }
        }

        #expect(peak.withLock { $0.peak } <= 3)
    }

    @Test func uncancellableCleanupRunsAfterCallerCancellation() async {
        let ran = OSAllocatedUnfairLock(initialState: false)
        let task = Task {
            try? await Task.sleep(for: .milliseconds(50))
            await runUncancellableCleanup {
                ran.withLock { $0 = true }
            }
        }
        task.cancel()
        await task.value
        #expect(ran.withLock { $0 })
    }
}
