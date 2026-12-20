//
//  AsyncSemaphore.swift
//  Windlass
//

import Foundation

/// A counting semaphore for `async`/`await`, used to bound the number of
/// in-flight S3 upload requests across all transfers. Cancellation-aware: a task
/// cancelled while waiting throws `CancellationError` instead of hanging. Waiters
/// are woken in FIFO order so none is starved under sustained contention.
actor AsyncSemaphore {
    /// Maximum permits handed out at once. Adjustable at runtime via `setLimit`.
    private var limit: Int
    /// Permits currently held by running tasks.
    private var inUse = 0

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }
    /// Suspended waiters in arrival order (front = next to wake).
    private var waiters: [Waiter] = []

    init(_ limit: Int) {
        self.limit = max(1, limit)
    }

    /// Acquires one permit, suspending until one is free when all are in use. Waiters are woken
    /// in arrival order.
    /// - Throws: `CancellationError` if the task is cancelled while suspended waiting.
    func wait() async throws {
        if inUse < limit {
            inUse += 1
            return
        }
        let id = UUID()
        // The handler and the continuation body both run on this actor without a suspension
        // in between, and the cancel has to hop back onto the actor to act — so by the time
        // `cancelWaiter` runs, the waiter is stored (or already woken), even for a task that
        // was cancelled before it got here.
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                waiters.append(Waiter(id: id, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    /// Releases one permit: hands the freed slot to the longest-waiting task, or lowers the
    /// in-use count when no task is waiting.
    func signal() {
        // Hand the freed slot straight to the longest-waiting task while we're within
        // the limit; otherwise (no waiter, or the limit was lowered below what's in
        // use) release the slot so `inUse` drains back down to the new limit.
        if inUse <= limit, !waiters.isEmpty {
            waiters.removeFirst().continuation.resume() // slot transferred; `inUse` unchanged
        } else {
            inUse -= 1
        }
    }

    /// Adjusts the concurrency limit at runtime. Raising it admits queued waiters
    /// immediately; lowering it never preempts in-flight work — `inUse` simply
    /// drains back down to the new limit as running tasks finish.
    func setLimit(_ newLimit: Int) {
        limit = max(1, newLimit)
        while inUse < limit, !waiters.isEmpty {
            inUse += 1
            waiters.removeFirst().continuation.resume()
        }
    }

    /// Wakes the cancelled waiter `id` with `CancellationError`. When it's no longer waiting,
    /// `signal` or `setLimit` already handed it a permit, which it keeps.
    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}
