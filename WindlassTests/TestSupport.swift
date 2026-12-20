//
//  TestSupport.swift
//  WindlassTests
//

import Foundation

/// Waits until `condition` holds, checking between short sleeps, and gives up after `timeout`
/// so a regression fails instead of hanging.
///
/// Used in place of fixed sleeps: with suites running in parallel the main actor can be slow
/// to get round to queued work, so "sleep 50 ms, then assert" flakes, while waiting for the
/// state itself returns as soon as it's reached.
/// - Parameters:
///   - timeout: How long to keep checking.
///   - condition: The state to wait for.
/// - Returns: Whether `condition` held before the timeout.
func waitUntil(timeout: Duration = .seconds(5), _ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}

/// A throwaway directory, optionally seeded with files, removed when the value goes away.
struct TemporaryDirectory: ~Copyable {
    let url: URL

    /// Creates the directory and the files in `files`.
    /// - Parameter files: Paths relative to the directory, each written with its own path as
    ///   its contents; intermediate directories are created as needed.
    init(files: [String] = []) throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("WindlassTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for path in files {
            let fileURL = url.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(path.utf8).write(to: fileURL)
        }
    }

    /// Creates an empty subdirectory.
    /// - Parameter name: The subdirectory's name.
    /// - Returns: Its URL.
    func directory(_ name: String) throws -> URL {
        let directory = url.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}
