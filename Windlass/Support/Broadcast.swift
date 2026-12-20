//
//  Broadcast.swift
//  Windlass
//

import Foundation

/// Hands every value sent to each current subscriber, through a stream of its own, so a change
/// reaches whoever is listening without the sender keeping track of who that is.
///
/// A subscription lasts as long as its stream: iterate it from a view's `.task`, and it ends
/// when the view goes away and the task is cancelled. Main-actor isolated (the project default).
final class Broadcast<Value: Sendable> {
    private var continuations: [UUID: AsyncStream<Value>.Continuation] = [:]

    /// The values sent from now on, in the order they are sent.
    func subscribe() -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream.makeStream(of: Value.self)
        let id = UUID()
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.continuations[id] = nil }
        }
        return stream
    }

    /// Hands `value` to every current subscriber.
    func send(_ value: Value) {
        for continuation in continuations.values {
            continuation.yield(value)
        }
    }

    /// How many subscriptions are open.
    var subscriberCount: Int { continuations.count }
}
