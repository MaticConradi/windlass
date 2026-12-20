//
//  ConflictPromptsTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

/// The conflict-prompt queue behind the Replace/Skip/Cancel dialog. SwiftUI may report a
/// dialog's dismissal before or after running the button action that caused it; both
/// orders are driven here explicitly, so the outcome is pinned rather than left to whichever
/// one the framework happens to use.
struct ConflictPromptsTests {
    private let prompts = ConflictPrompts<String>()
    /// Every settled prompt as "<resolution>:<payload>", in order.
    private let settled = Recorder()

    private final class Recorder {
        var entries: [String] = []
    }

    init() {
        let settled = self.settled
        prompts.onResolve = { resolution, payload in settled.entries.append("\(resolution):\(payload)") }
    }

    private func request(window: UUID = UUID()) -> ConflictRequest {
        ConflictRequest(id: UUID(), conflictCount: 1, totalCount: 2, windowID: window)
    }

    @Test func promptsAreShownOneAtATimeInArrivalOrder() async {
        let first = request(), second = request()
        prompts.enqueue(first, payload: "first")
        prompts.enqueue(second, payload: "second")
        #expect(prompts.current?.id == first.id)

        prompts.resolve(first.id, with: .replaceConflicts)
        // A gap between prompts, so the dialog dismisses before the next one is presented.
        #expect(prompts.current == nil)
        #expect(await waitUntil { prompts.current?.id == second.id })
        #expect(settled.entries == ["replaceConflicts:first"])
    }

    @Test func closingAfterTheAnswerLeavesTheNextPromptAlone() async {
        let first = request(), second = request()
        prompts.enqueue(first, payload: "first")
        prompts.enqueue(second, payload: "second")

        prompts.resolve(first.id, with: .replaceConflicts)
        await prompts.promptClosed().value

        #expect(settled.entries == ["replaceConflicts:first"])
        #expect(await waitUntil { prompts.current?.id == second.id })
    }

    @Test func closingBeforeTheAnswerStillKeepsTheAnswer() async {
        let first = request(), second = request()
        prompts.enqueue(first, payload: "first")
        prompts.enqueue(second, payload: "second")

        let closing = prompts.promptClosed()
        prompts.resolve(first.id, with: .skipConflicts)
        await closing.value

        #expect(settled.entries == ["skipConflicts:first"])
        #expect(await waitUntil { prompts.current?.id == second.id })
    }

    @Test func closingWithoutAnAnswerCancelsThePrompt() async {
        let only = request()
        prompts.enqueue(only, payload: "only")

        await prompts.promptClosed().value

        #expect(settled.entries == ["cancel:only"])
        #expect(prompts.current == nil)
    }

    @Test func aLateAnswerCannotResolveADifferentPrompt() async {
        let first = request(), second = request()
        prompts.enqueue(first, payload: "first")
        prompts.enqueue(second, payload: "second")

        prompts.resolve(first.id, with: .replaceConflicts)
        prompts.resolve(first.id, with: .cancel)

        #expect(settled.entries == ["replaceConflicts:first"])
        #expect(await waitUntil { prompts.current?.id == second.id })
    }

    @Test func closingAWindowCancelsOnlyItsPrompts() async {
        let closed = UUID(), open = UUID()
        let shown = request(window: closed), waiting = request(window: open), alsoClosed = request(window: closed)
        prompts.enqueue(shown, payload: "shown")
        prompts.enqueue(waiting, payload: "waiting")
        prompts.enqueue(alsoClosed, payload: "alsoClosed")

        prompts.cancel { $0.windowID == closed }

        #expect(settled.entries == ["cancel:shown", "cancel:alsoClosed"])
        // The other window's prompt comes up in its turn, as after an answer.
        #expect(prompts.current == nil)
        #expect(await waitUntil { prompts.current?.id == waiting.id })
    }

    @Test func cancelAllSettlesEveryQueuedPrompt() {
        prompts.enqueue(request(), payload: "first")
        prompts.enqueue(request(), payload: "second")

        prompts.cancelAll()

        #expect(settled.entries == ["cancel:first", "cancel:second"])
        #expect(prompts.current == nil)
    }
}
