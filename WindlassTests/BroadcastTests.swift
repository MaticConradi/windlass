//
//  BroadcastTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

/// How changes reach every open window: each subscriber gets every value, in order, until its
/// listening ends.
struct BroadcastTests {
    @Test func everySubscriberGetsEveryValueInOrder() async {
        let broadcast = Broadcast<Int>()
        let first = broadcast.subscribe(), second = broadcast.subscribe()

        broadcast.send(1)
        broadcast.send(2)

        var firstIterator = first.makeAsyncIterator(), secondIterator = second.makeAsyncIterator()
        #expect(await [firstIterator.next(), firstIterator.next()] == [1, 2])
        #expect(await [secondIterator.next(), secondIterator.next()] == [1, 2])
    }

    @Test func aSubscriberHearsOnlyWhatIsSentAfterItJoins() async {
        let broadcast = Broadcast<Int>()
        broadcast.send(1)
        let late = broadcast.subscribe()

        broadcast.send(2)

        var iterator = late.makeAsyncIterator()
        #expect(await iterator.next() == 2)
    }

    @Test func listeningEndsWithTheTaskThatListens() async {
        let broadcast = Broadcast<Int>()
        let listener = Task { for await _ in broadcast.subscribe() {} }
        #expect(await waitUntil { broadcast.subscriberCount == 1 })

        // A window's `.task` is cancelled when the window closes.
        listener.cancel()

        #expect(await waitUntil { broadcast.subscriberCount == 0 })
    }
}
