//
//  AsyncSemaphoreTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

struct AsyncSemaphoreTests {

    // Permit accounting: with a limit of 2, many tasks all complete (no deadlock) and
    // never exceed the limit concurrently.
    @Test func boundsConcurrencyAndCompletesAll() async {
        let semaphore = AsyncSemaphore(2)
        let counter = Counter()

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    try? await semaphore.wait()
                    await counter.enter(max: 2)
                    // brief overlap window
                    try? await Task.sleep(for: .milliseconds(1))
                    await counter.leave()
                    await semaphore.signal()
                }
            }
        }
        #expect(await counter.completed == 20)
        #expect(await counter.everExceeded == false)
    }

    // A waiter cancelled while parked throws CancellationError, and the permit it would
    // have taken stays available (no leak/deadlock): a later waiter still proceeds.
    @Test func cancelledWaiterDoesNotLeakPermit() async throws {
        let semaphore = AsyncSemaphore(1)
        try await semaphore.wait() // take the only permit

        let waiter = Task { try await semaphore.wait() }
        // Give it a moment to park, then cancel.
        try? await Task.sleep(for: .milliseconds(5))
        waiter.cancel()

        await #expect(throws: CancellationError.self) { try await waiter.value }

        // Release the held permit; a fresh waiter must be able to acquire it.
        await semaphore.signal()
        let acquired = Task { try await semaphore.wait() }
        await #expect(throws: Never.self) { try await acquired.value }
        await semaphore.signal()
    }

    // Raising the limit admits parked waiters immediately.
    @Test func raisingLimitAdmitsWaiters() async throws {
        let semaphore = AsyncSemaphore(1)
        try await semaphore.wait()

        let waiter = Task { try await semaphore.wait() }
        try? await Task.sleep(for: .milliseconds(5))
        await semaphore.setLimit(2) // should wake the parked waiter

        await #expect(throws: Never.self) { try await waiter.value }
    }
}

private actor Counter {
    private(set) var active = 0
    private(set) var completed = 0
    private(set) var everExceeded = false

    func enter(max: Int) {
        active += 1
        if active > max { everExceeded = true }
    }
    func leave() {
        active -= 1
        completed += 1
    }
}
