//
//  UploadPlan.swift
//  Windlass
//

import Foundation

/// Turns the top-level URLs of one drop or pick into the concrete upload work, and says
/// which of them held nothing.
///
/// Split out of `TransferCoordinator` because that type is main-actor isolated and sits
/// behind a live `S3Service`, which put this — the part that decides whether a drop
/// produces anything at all — out of reach of tests.
nonisolated enum UploadPlan {
    /// One dropped or picked item, expanded to the files it uploads.
    struct Item: Sendable, Equatable {
        /// The item as the user dropped it.
        let topURL: URL
        /// Whether `topURL` is a directory, and so uploads as an aggregate row.
        let isFolder: Bool
        /// The regular files to upload; empty when the item held none.
        let entries: [UploadEntry]
    }

    /// A drop split into the items that will upload and the ones that expanded to nothing.
    struct Plan: Sendable, Equatable {
        /// Items with at least one file to upload.
        let items: [Item]
        /// Items that held no uploadable files — an empty folder, or one containing only
        /// hidden files. Named so the user can be told which ones went nowhere.
        let skipped: [URL]
    }

    /// How one dropped URL expands into the files an upload writes.
    ///
    /// A folder's keys are relative to its *parent*, so uploading it reproduces the folder
    /// itself; a single file goes straight under the destination prefix.
    /// - Parameters:
    ///   - topURL: The dropped or picked item.
    ///   - prefix: The destination folder prefix; "" uploads to the bucket root.
    ///   - isDirectory: Whether `topURL` is a directory.
    /// - Returns: The expanded item, whose `entries` are empty when nothing can be uploaded.
    static func expand(topURL: URL, prefix: String, isDirectory: Bool) -> Item {
        if isDirectory {
            return Item(topURL: topURL, isFolder: true,
                        entries: UploadEnumerator.entries(topURL: topURL, prefix: prefix))
        }
        return Item(topURL: topURL, isFolder: false,
                    entries: [UploadEntry(url: topURL,
                                          key: prefix + topURL.lastPathComponent,
                                          size: UploadEnumerator.fileSize(of: topURL))])
    }

    /// Splits expanded items into what will upload and what held nothing.
    /// - Parameter items: The expanded drop.
    /// - Returns: The split plan.
    static func plan(_ items: [Item]) -> Plan {
        Plan(items: items.filter { !$0.entries.isEmpty },
             skipped: items.filter { $0.entries.isEmpty }.map(\.topURL))
    }

    /// The message shown when a whole drop expanded to nothing — previously this case
    /// returned in silence and the drop simply evaporated.
    /// - Parameter skipped: The dropped items that held no files.
    /// - Returns: A sentence naming them, or a generic fallback when none are known.
    static func emptyDropMessage(skipped: [URL]) -> String {
        guard !skipped.isEmpty else { return "Nothing to upload." }
        let names = skipped.map { "“\($0.lastPathComponent)”" }.joined(separator: ", ")
        return "\(names) had no files to upload."
    }
}
