//
//  FileBatchProgress.swift
//  Windlass
//

import os

/// One progress line for a folder's files transferred side by side: the bytes done out of the
/// folder's total, and an "Uploaded 3 of 12 files" count beneath it.
///
/// Updates come from whichever tasks are moving the files, so each is folded in and reported
/// while holding a lock. Reports therefore reach the sink in the order they were made, and the
/// overall fraction never steps back — nor does a file's own, should it restart.
nonisolated struct FileBatchProgress: Sendable {
    private struct State {
        /// The bytes done of each file still in flight.
        var running: [Int: Int64] = [:]
        /// The bytes done across the batch: every settled file whole, plus `running`.
        var bytes: Int64 = 0
        var completed = 0
        var skipped = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let sizes: [Int64]
    private let totalBytes: Int64
    private let verb: String
    private let report: @Sendable (TransferProgress) -> Void

    /// - Parameters:
    ///   - sizes: Each file's size in bytes, indexed as the files are reported.
    ///   - verb: The past-tense action for the count line, e.g. "Uploaded".
    ///   - report: Receives the progress after every update. Called with the lock held, so it
    ///     must neither block nor update this progress.
    init(sizes: [Int64], verb: String, report: @escaping @Sendable (TransferProgress) -> Void) {
        self.sizes = sizes
        self.totalBytes = sizes.reduce(0, +)
        self.verb = verb
        self.report = report
    }

    /// The number of files skipped so far.
    var skipped: Int { state.withLock { $0.skipped } }

    /// Records that `file` is `fraction` (0...1) of the way through. A value below one it has
    /// already reported is ignored.
    func advance(_ file: Int, to fraction: Double) {
        let bytes = Int64(min(max(fraction, 0), 1) * Double(sizes[file]))
        state.withLock { state in
            let previous = state.running[file] ?? 0
            guard bytes > previous else { return }
            state.running[file] = bytes
            state.bytes += bytes - previous
            emit(state)
        }
    }

    /// Records that `file` is done.
    func finish(_ file: Int) {
        settle(file, skipped: false)
    }

    /// Records that `file` was skipped. Its bytes count as done, so the bar still reaches the end.
    func skip(_ file: Int) {
        settle(file, skipped: true)
    }

    private func settle(_ file: Int, skipped: Bool) {
        state.withLock { state in
            state.bytes += sizes[file] - (state.running.removeValue(forKey: file) ?? 0)
            if skipped { state.skipped += 1 } else { state.completed += 1 }
            emit(state)
        }
    }

    private func emit(_ state: State) {
        // A batch with no bytes to speak of — all empty files — moves by files instead.
        let settled = state.completed + state.skipped
        let fraction = totalBytes > 0
            ? min(1, Double(state.bytes) / Double(totalBytes))
            : (sizes.isEmpty ? 1 : Double(settled) / Double(sizes.count))
        var detail = Formatters.progress(verb, done: state.completed, of: sizes.count) + " files"
        if state.skipped > 0 { detail += " (\(state.skipped) skipped)" }
        report(TransferProgress(fraction: fraction, detail: detail))
    }
}
