//
//  TransferQueue.swift
//  Windlass
//

import Foundation

/// The terminal outcome of a queued operation.
nonisolated enum TransferOutcome: Sendable, Equatable {
    case completed
    case cancelled
    case failed(String)
}

/// A bounded work queue for transfers: runs at most `maxConcurrent` operations at once,
/// tracks queued and running work by id, and honors a cancel issued at any point in an
/// operation's life — including before it has been admitted.
///
/// The two-step `admit` → `submit` handoff exists so a caller can reserve an id before the
/// `await`s it needs to prepare an operation (retaining sessions, opening files). A cancel
/// arriving during that window is recorded against the reserved id, so it is never lost and
/// the operation never runs.
final class TransferQueue {
    /// A unit of work: it receives a progress sink and reports progress through it until it
    /// returns (success), throws `CancellationError` (cancelled), or throws (failure).
    typealias Operation = @Sendable (@escaping @Sendable (TransferProgress) -> Void) async throws -> Void

    private struct QueuedWork {
        let id: UUID
        let operation: Operation
        let onProgress: (TransferProgress) -> Void
        let onFinish: (TransferOutcome) -> Void
    }

    private let maxConcurrent: Int
    private var queued: [QueuedWork] = []
    private var running: [UUID: Task<Void, Never>] = [:]
    /// Ids reserved by `admit` but not yet `submit`ted.
    private var reserved: Set<UUID> = []
    /// Reserved ids cancelled before their `submit`, so `submit` refuses them.
    private var cancelledWhileReserved: Set<UUID> = []
    /// Set by `cancelAll`; makes `admit`/`submit` refuse further work so nothing slips in
    /// behind the drain.
    private var isShuttingDown = false

    /// Creates a queue that runs at most `maxConcurrent` operations concurrently.
    /// - Parameter maxConcurrent: The concurrency ceiling; clamped to at least 1.
    init(maxConcurrent: Int) {
        self.maxConcurrent = max(1, maxConcurrent)
    }

    /// The number of operations currently running.
    var runningCount: Int { running.count }
    /// The number of admitted operations waiting for a free slot.
    var queuedCount: Int { queued.count }

    /// Reserves `id` before any `await`, so a cancel issued while the caller is still
    /// preparing the operation is recorded rather than lost.
    /// - Parameter id: The transfer id to reserve.
    /// - Returns: `false` when the queue is shutting down, in which case the caller should
    ///   release whatever it acquired and not call `submit`.
    func admit(_ id: UUID) -> Bool {
        guard !isShuttingDown else { return false }
        reserved.insert(id)
        return true
    }

    /// Queues `operation` under a previously admitted `id`, running it when a slot frees.
    /// - Parameters:
    ///   - id: The id reserved by `admit`.
    ///   - immediate: Whether to start it right away, past the concurrency limit, rather than
    ///     wait for a slot — for work someone is blocked on, such as a drop into Finder that
    ///     shouldn't sit behind long downloads. It still takes a slot while it runs.
    ///   - operation: The work to run.
    ///   - onProgress: Invoked on the main actor for each progress update, and once with a
    ///     zero fraction when the operation starts running.
    ///   - onFinish: Invoked on the main actor exactly once when the operation reaches a
    ///     terminal state — including when it is dropped from the queue unrun.
    /// - Returns: `false` when `id` was cancelled (or the queue shut down) between `admit`
    ///   and `submit`; `onFinish` is not called in that case and the caller owns cleanup.
    @discardableResult
    func submit(id: UUID, immediate: Bool = false, operation: @escaping Operation,
                onProgress: @escaping (TransferProgress) -> Void,
                onFinish: @escaping (TransferOutcome) -> Void) -> Bool {
        reserved.remove(id)
        // Refuse if cancelled during the caller's prepare window, or if the queue shut down
        // meanwhile — either way the caller owns releasing what it acquired.
        let wasCancelled = cancelledWhileReserved.remove(id) != nil
        guard !isShuttingDown, !wasCancelled else { return false }
        let work = QueuedWork(id: id, operation: operation, onProgress: onProgress, onFinish: onFinish)
        if immediate {
            run(work)
        } else {
            queued.append(work)
            pump()
        }
        return true
    }

    /// Releases a reservation whose operation could not be prepared (e.g. its session
    /// retain failed), so `submit` is never called for it.
    /// - Parameter id: The reserved id to drop.
    /// - Returns: `true` when the reservation had been cancelled in the meantime, so the
    ///   caller can report the transfer as cancelled rather than failed.
    func abandon(_ id: UUID) -> Bool {
        reserved.remove(id)
        return cancelledWhileReserved.remove(id) != nil
    }

    /// Cancels `id` wherever it is: running (cooperatively), queued (dropped and finished as
    /// `.cancelled`), or reserved but not yet submitted (recorded, so `submit` refuses it).
    /// - Parameter id: The transfer id to cancel.
    func cancel(_ id: UUID) {
        if let task = running[id] {
            task.cancel()
            return
        }
        if let index = queued.firstIndex(where: { $0.id == id }) {
            let work = queued.remove(at: index)
            work.onFinish(.cancelled)
            return
        }
        if reserved.contains(id) {
            cancelledWhileReserved.insert(id)
        }
    }

    /// Cancels everything and waits for running operations to unwind, then refuses further
    /// admissions. Queued work is finished as `.cancelled` so its resources are released.
    func cancelAll() async {
        isShuttingDown = true
        let dropped = queued
        queued.removeAll()
        for work in dropped { work.onFinish(.cancelled) }

        let tasks = Array(running.values)
        tasks.forEach { $0.cancel() }
        for task in tasks { await task.value }
    }

    private func pump() {
        while running.count < maxConcurrent, !queued.isEmpty {
            run(queued.removeFirst())
        }
    }

    private func run(_ work: QueuedWork) {
        running[work.id] = Task { [weak self] in
            await self?.execute(work)
        }
    }

    private func execute(_ work: QueuedWork) async {
        work.onProgress(TransferProgress(fraction: 0, detail: nil))

        // Progress is coalescable — only the latest fraction matters — so keep just the
        // newest update. Unbounded buffering makes the main-actor consumer drain every stale
        // tick before the terminal state can land, lagging completion on a busy folder.
        let (stream, continuation) = AsyncStream<TransferProgress>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let consumer = Task { @MainActor in
            for await progress in stream { work.onProgress(progress) }
        }

        let outcome: TransferOutcome
        do {
            try await work.operation { continuation.yield($0) }
            outcome = .completed
        } catch is CancellationError {
            outcome = .cancelled
        } catch {
            outcome = .failed(S3Error.message(for: error))
        }
        continuation.finish()
        await consumer.value

        running[work.id] = nil
        work.onFinish(outcome)
        pump()
    }
}
