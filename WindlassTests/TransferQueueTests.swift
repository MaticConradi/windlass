//
//  TransferQueueTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

struct TransferQueueTests {
    /// A signal a test can await on and fulfill, to drive operation timing deterministically.
    /// An actor so it can be touched from the `@Sendable` operation bodies.
    private actor Gate {
        private var continuations: [CheckedContinuation<Void, Never>] = []
        private var isOpen = false

        func wait() async {
            if isOpen { return }
            await withCheckedContinuation { continuations.append($0) }
        }

        func open() {
            isOpen = true
            let waiters = continuations
            continuations.removeAll()
            for waiter in waiters { waiter.resume() }
        }
    }

    /// A boolean an `@Sendable` operation can set and a test can read.
    private actor Flag {
        private(set) var value = false
        func set() { value = true }
    }

    private func newID() -> UUID { UUID() }

    @Test func runsAnOperationToCompletion() async {
        let queue = TransferQueue(maxConcurrent: 2)
        let id = newID()

        #expect(queue.admit(id))
        let outcome = await withCheckedContinuation { continuation in
            queue.submit(id: id, operation: { _ in }, onProgress: { _ in },
                         onFinish: { continuation.resume(returning: $0) })
        }
        #expect(outcome == .completed)
    }

    @Test func respectsTheConcurrencyCeiling() async {
        let queue = TransferQueue(maxConcurrent: 2)
        let gate = Gate()
        var finished = 0

        for _ in 0..<10 {
            let id = newID()
            #expect(queue.admit(id))
            queue.submit(id: id, operation: { _ in await gate.wait() },
                         onProgress: { _ in }, onFinish: { _ in finished += 1 })
        }

        // Every operation blocks on the gate, so once two are running the split is stable.
        #expect(await waitUntil { queue.runningCount == 2 })
        #expect(queue.queuedCount == 8)

        await gate.open()
        #expect(await waitUntil { finished == 10 })
    }

    @Test func anImmediateOperationStartsPastTheCeiling() async {
        let queue = TransferQueue(maxConcurrent: 1)
        let blocker = Gate()
        let immediateRan = Flag()
        let queuedRan = Flag()

        let blockingID = newID()
        #expect(queue.admit(blockingID))
        queue.submit(id: blockingID, operation: { _ in await blocker.wait() },
                     onProgress: { _ in }, onFinish: { _ in })
        #expect(await waitUntil { queue.runningCount == 1 })

        let queuedID = newID()
        #expect(queue.admit(queuedID))
        queue.submit(id: queuedID, operation: { _ in await queuedRan.set() },
                     onProgress: { _ in }, onFinish: { _ in })

        let immediateID = newID()
        #expect(queue.admit(immediateID))
        var immediateOutcome: TransferOutcome?
        queue.submit(id: immediateID, immediate: true, operation: { _ in await immediateRan.set() },
                     onProgress: { _ in }, onFinish: { immediateOutcome = $0 })

        // The immediate one runs alongside the blocker; the ordinary one still waits its turn.
        #expect(await waitUntil { immediateOutcome == .completed })
        #expect(await immediateRan.value)
        #expect(await queuedRan.value == false)
        #expect(queue.queuedCount == 1)

        await blocker.open()
        #expect(await waitUntil { await queuedRan.value })
    }

    @Test func cancellingAQueuedOperationFinishesItCancelledWithoutRunning() async {
        let queue = TransferQueue(maxConcurrent: 1)
        let blocker = Gate()
        let ran = Flag()
        var outcome: TransferOutcome?

        let blockingID = newID()
        #expect(queue.admit(blockingID))
        queue.submit(id: blockingID, operation: { _ in await blocker.wait() },
                     onProgress: { _ in }, onFinish: { _ in })

        let queuedID = newID()
        #expect(queue.admit(queuedID))
        queue.submit(id: queuedID, operation: { _ in await ran.set() },
                     onProgress: { _ in }, onFinish: { outcome = $0 })

        #expect(await waitUntil { queue.runningCount == 1 })
        queue.cancel(queuedID)

        #expect(outcome == .cancelled)
        #expect(queue.queuedCount == 0)

        await blocker.open()
        #expect(await waitUntil { queue.runningCount == 0 })
        #expect(await ran.value == false)
    }

    @Test func cancellingBetweenAdmitAndSubmitRefusesTheSubmit() async {
        let queue = TransferQueue(maxConcurrent: 1)
        let id = newID()
        let ran = Flag()
        var finishCalls = 0

        #expect(queue.admit(id))
        // The window the caller is in while retaining sessions / opening files.
        queue.cancel(id)

        let accepted = queue.submit(id: id, operation: { _ in await ran.set() },
                                    onProgress: { _ in }, onFinish: { _ in finishCalls += 1 })

        #expect(!accepted)
        // Refused work is never stored, so there is nothing that could run it later.
        #expect(queue.runningCount == 0)
        #expect(queue.queuedCount == 0)
        #expect(await ran.value == false)
        // The caller owns cleanup when submit is refused, so onFinish must not also fire.
        #expect(finishCalls == 0)
    }

    @Test func cancellingARunningOperationReportsCancelled() async {
        let queue = TransferQueue(maxConcurrent: 1)
        let started = Gate()
        var outcome: TransferOutcome?

        let id = newID()
        #expect(queue.admit(id))
        queue.submit(
            id: id,
            operation: { _ in
                await started.open()
                try await Task.sleep(for: .seconds(5))
            },
            onProgress: { _ in },
            onFinish: { outcome = $0 }
        )

        await started.wait()
        queue.cancel(id)

        #expect(await waitUntil { outcome != nil })
        #expect(outcome == .cancelled)
    }

    @Test func cancelAllFinishesQueuedWorkAndAwaitsRunning() async {
        let queue = TransferQueue(maxConcurrent: 1)
        let started = Gate()
        var outcomes: [TransferOutcome] = []

        let runningID = newID()
        #expect(queue.admit(runningID))
        queue.submit(id: runningID,
                     operation: { _ in
                         await started.open()
                         try await Task.sleep(for: .seconds(2))
                     },
                     onProgress: { _ in }, onFinish: { outcomes.append($0) })

        let queuedID = newID()
        #expect(queue.admit(queuedID))
        queue.submit(id: queuedID, operation: { _ in }, onProgress: { _ in },
                     onFinish: { outcomes.append($0) })

        await started.wait()
        await queue.cancelAll()

        // Both the running and the queued transfer report a terminal outcome, so nothing is
        // left holding resources — the fix for the quit-time scoped-access/session leak.
        #expect(outcomes.count == 2)
        #expect(outcomes.allSatisfy { $0 == .cancelled })
        #expect(queue.runningCount == 0)
        #expect(queue.queuedCount == 0)
    }

    @Test func admitIsRefusedAfterShutdown() async {
        let queue = TransferQueue(maxConcurrent: 1)
        await queue.cancelAll()

        #expect(!queue.admit(newID()))
    }

    @Test func progressArrivesInOrderAndReachesTheFinalValue() async {
        let queue = TransferQueue(maxConcurrent: 1)
        let gate = Gate()
        var fractions: [Double] = []
        var finished = false

        let id = newID()
        #expect(queue.admit(id))
        queue.submit(
            id: id,
            operation: { report in
                // Await between reports so the coalescing buffer doesn't collapse them —
                // production progress is spaced out the same way.
                report(TransferProgress(fraction: 0.25, detail: nil))
                await gate.wait()
                report(TransferProgress(fraction: 1.0, detail: nil))
            },
            onProgress: { fractions.append($0.fraction) },
            onFinish: { _ in finished = true }
        )

        #expect(await waitUntil { fractions.contains(0.25) })
        await gate.open()
        // The queue drains every pending progress update before reporting the finish.
        #expect(await waitUntil { finished })

        // Leading 0 is the synthesized "running" tick; fractions never go backwards, and the
        // final value always lands (progress is coalescable, so middle ticks may be dropped).
        #expect(fractions.first == 0)
        #expect(fractions.last == 1.0)
        #expect(fractions == fractions.sorted())
    }
}
