//
//  ConflictPrompts.swift
//  Windlass
//

import Foundation
import Observation

/// The Replace/Skip/Cancel prompts waiting on the user, shown one at a time in arrival order.
///
/// Built so the outcome doesn't depend on the order in which SwiftUI reports a dialog's button
/// action and its dismissal:
/// - An answer names the request it was given for, so it can only ever resolve that prompt —
///   never the next one in line.
/// - A dialog closing with no answer counts as Cancel, but that is decided a turn later: by
///   then any button action that caused the close has run, and its answer wins.
/// - Each prompt gets a presentation of its own. Once one is answered `current` drops to `nil`
///   and the next is published a turn later, so the dialog's binding goes false → true rather
///   than swapping requests under a dialog still on screen (SwiftUI ignores a change to
///   presented data).
///
/// Generic over the payload so it holds no transfer logic and can be tested in isolation.
@Observable
final class ConflictPrompts<Payload> {
    /// The prompt to show, or `nil` while none is due — including the moment between two
    /// queued prompts.
    private(set) var current: ConflictRequest?

    /// Receives each prompt's payload once it is settled: answered, cancelled because its
    /// dialog closed unanswered, or dropped by `cancelAll`.
    @ObservationIgnored var onResolve: ((ConflictResolution, Payload) -> Void)?

    /// Prompts not yet settled, in arrival order.
    @ObservationIgnored private var queue: [(request: ConflictRequest, payload: Payload)] = []
    /// Prompts whose dialog closed before an answer for them arrived. Cancelled when the close
    /// settles, unless the answer turns up first.
    @ObservationIgnored private var closedUnanswered: Set<ConflictRequest.ID> = []

    /// Queues a prompt, showing it straight away when no other is up.
    /// - Parameters:
    ///   - request: What the prompt shows.
    ///   - payload: Handed to `onResolve` with the user's answer.
    func enqueue(_ request: ConflictRequest, payload: Payload) {
        queue.append((request, payload))
        showNextIfIdle()
    }

    /// Settles the prompt `id` with `resolution`. Does nothing if that prompt is already
    /// settled, so a late or repeated answer can't touch another prompt.
    /// - Parameters:
    ///   - id: The request the answer was given for.
    ///   - resolution: The user's answer.
    func resolve(_ id: ConflictRequest.ID, with resolution: ConflictResolution) {
        guard let index = queue.firstIndex(where: { $0.request.id == id }) else { return }
        let entry = queue.remove(at: index)
        closedUnanswered.remove(id)
        if current?.id == id {
            current = nil
            settleLater()
        }
        onResolve?(resolution, entry.payload)
    }

    /// Reports that the dialog closed. The prompt it was showing is cancelled a turn later
    /// unless an answer for it arrives first.
    /// - Returns: The deferred settling work, so tests can await it.
    @discardableResult
    func promptClosed() -> Task<Void, Never> {
        if let shown = current?.id {
            closedUnanswered.insert(shown)
            current = nil
        }
        return settleLater()
    }

    /// Cancels the queued prompts `shouldCancel` picks — those of a window that has closed, say —
    /// so their payloads can release what they hold. The next prompt is shown in its turn.
    /// - Parameter shouldCancel: Picks the prompts to cancel.
    func cancel(where shouldCancel: (ConflictRequest) -> Bool) {
        let dropped = queue.filter { shouldCancel($0.request) }
        guard !dropped.isEmpty else { return }
        queue.removeAll { shouldCancel($0.request) }
        for entry in dropped { closedUnanswered.remove(entry.request.id) }
        if let shown = current, shouldCancel(shown) {
            current = nil
            settleLater()
        }
        for entry in dropped { onResolve?(.cancel, entry.payload) }
    }

    /// Cancels every queued prompt — at shutdown, so their payloads can release what they hold.
    func cancelAll() {
        let dropped = queue
        queue.removeAll()
        closedUnanswered.removeAll()
        current = nil
        for entry in dropped { onResolve?(.cancel, entry.payload) }
    }

    /// Cancels prompts that closed unanswered and shows the next one, after letting the
    /// current main-actor work finish.
    @discardableResult
    private func settleLater() -> Task<Void, Never> {
        Task {
            // Behind everything already queued on the main actor: by the time this runs,
            // SwiftUI has run the button action (if any) behind the close.
            await Task.yield()
            for id in closedUnanswered { resolve(id, with: .cancel) }
            showNextIfIdle()
        }
    }

    private func showNextIfIdle() {
        guard current == nil else { return }
        current = queue.first { !closedUnanswered.contains($0.request.id) }?.request
    }
}
