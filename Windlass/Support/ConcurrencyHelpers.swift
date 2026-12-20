//
//  ConcurrencyHelpers.swift
//  Windlass
//

import Foundation

/// Runs `operation` over `items` in a throwing task group, keeping at most `limit`
/// operations in flight at once. As each finishes, the next element is admitted (a
/// sliding window), so a long tail never leaves the group under-filled.
///
/// `nonisolated` so the group is driven on the caller's executor (the `S3Service` actor, or
/// none) — under the project's default `MainActor` isolation it would otherwise hop to the
/// main thread to admit every element.
/// - Parameters:
///   - limit: The maximum number of operations running concurrently (clamped to at least 1).
///   - items: The elements to process, admitted in iteration order.
///   - operation: The asynchronous work for one element; throwing aborts the group.
/// - Throws: The first error thrown by any `operation`, after the remaining tasks unwind.
nonisolated func withBoundedTaskGroup<Element: Sendable, S: Sequence>(
    limit: Int,
    items: S,
    operation: @escaping @Sendable (Element) async throws -> Void
) async throws where S.Element == Element {
    try await withBoundedTaskGroup(limit: limit, items: items, operation: operation, onResult: { _ in })
}

/// Runs `operation` over `items` like `withBoundedTaskGroup(limit:items:operation:)`, handing
/// each result to `onResult` as its operation finishes.
///
/// `onResult` runs in the calling task, for one result at a time, in completion order — so it
/// can tally progress in a local variable, and report it without ever stepping backwards,
/// with no lock.
/// - Parameters:
///   - limit: The maximum number of operations running concurrently (clamped to at least 1).
///   - items: The elements to process, admitted in iteration order.
///   - operation: The asynchronous work for one element; throwing aborts the group.
///   - onResult: Receives each finished operation's result. Not called for one that throws.
/// - Throws: The first error thrown by any `operation`, after the remaining tasks unwind.
nonisolated func withBoundedTaskGroup<Element: Sendable, Output: Sendable, S: Sequence>(
    limit: Int,
    items: S,
    operation: @escaping @Sendable (Element) async throws -> Output,
    onResult: (Output) -> Void
) async throws where S.Element == Element {
    try await withBoundedTaskGroup(limit: limit, weightLimit: .max, weight: { _ in 0 }, items: items,
                                   operation: operation, onResult: onResult)
}

/// Runs `operation` over `items` like the other `withBoundedTaskGroup` overloads, while also
/// keeping the combined `weight` of the operations in flight within `weightLimit` — say, the
/// bytes they hold on disk.
///
/// Elements are still admitted in iteration order, so one that doesn't fit waits (and holds
/// back those after it) until enough in flight has finished; one heavier than the whole limit
/// runs on its own rather than never.
/// - Parameters:
///   - limit: The maximum number of operations running concurrently (clamped to at least 1).
///   - weightLimit: The most combined weight in flight at once.
///   - weight: An element's weight. Called on the caller's executor, once per element.
///   - items: The elements to process, admitted in iteration order.
///   - operation: The asynchronous work for one element; throwing aborts the group.
///   - onResult: Receives each finished operation's result, as in
///     `withBoundedTaskGroup(limit:items:operation:onResult:)`.
/// - Throws: The first error thrown by any `operation`, after the remaining tasks unwind.
nonisolated func withBoundedTaskGroup<Element: Sendable, Output: Sendable, S: Sequence>(
    limit: Int,
    weightLimit: Int64,
    weight: (Element) -> Int64,
    items: S,
    operation: @escaping @Sendable (Element) async throws -> Output,
    onResult: (Output) -> Void = { _ in }
) async throws where S.Element == Element {
    let cap = max(1, limit)
    try await withThrowingTaskGroup(of: (output: Output, weight: Int64).self) { group in
        var iterator = items.makeIterator()
        var next = iterator.next()
        var active = 0
        var activeWeight: Int64 = 0
        func admit() {
            while let element = next, active < cap {
                let elementWeight = weight(element)
                // Subtracted rather than summed, so a near-`Int64.max` weight can't overflow.
                guard active == 0 || elementWeight <= weightLimit - activeWeight else { return }
                group.addTask { (try await operation(element), elementWeight) }
                active += 1
                activeWeight += elementWeight
                next = iterator.next()
            }
        }
        admit()
        while let finished = try await group.next() {
            active -= 1
            activeWeight -= finished.weight
            onResult(finished.output)
            admit()
        }
    }
}

/// Runs `cleanup` to completion in a detached, uncancelled task and waits for it,
/// so cancellation of the calling task can't skip it. Any error `cleanup` throws is
/// ignored — it is best-effort teardown.
/// - Parameter cleanup: The teardown work to run regardless of the caller's cancellation.
nonisolated func runUncancellableCleanup(_ cleanup: @escaping @Sendable () async -> Void) async {
    await Task.detached { await cleanup() }.value
}
