//
//  DownloadPlan.swift
//  Windlass
//

import Foundation

/// Lays out the objects under a folder or bucket as the local tree a download writes: the
/// directories to create, and the file each object becomes.
///
/// Keys aren't paths, and a listing can hold things no Mac folder can: a key with a "." or ".."
/// segment, which would write outside the download; an object at "a/b" alongside objects under
/// "a/b/", where "b" can't be both a file and a folder; and keys that differ only in case or
/// Unicode normalization, which a Mac volume usually treats as one name. The plan settles all of
/// that before anything is written:
///
/// - A key with a "." or ".." segment can't be placed safely, so it's left out.
/// - A file whose name a folder needs, or that another file already has, is numbered the way
///   Finder numbers a copy ("b 2.txt"), so nothing that can be saved is lost.
///
/// Split out of `TransferEngine` so these rules can be tested without a server.
nonisolated enum DownloadPlan {
    /// One object, and where it lands.
    struct File: Sendable, Equatable {
        /// The object's key.
        let key: String
        /// Where the object lands, relative to the download's root, one element per component.
        let path: [String]
        /// The object's size in bytes, or 0 when the listing didn't say.
        let size: Int64
    }

    /// The tree a download writes.
    struct Plan: Sendable, Equatable {
        /// Every folder to create below the root, relative to it, each listed after its parent.
        /// Includes the empty folders that folder markers stand for.
        let directories: [[String]]
        /// The objects to download.
        let files: [File]
        /// The keys left out because they can't be placed safely.
        let skipped: [String]
    }

    /// Lays out the objects under `prefix`.
    /// - Parameters:
    ///   - keys: Every key under `prefix`, folder markers included.
    ///   - sizes: The size of each object, by key, where the listing reported one.
    ///   - prefix: The folder (or "" for a bucket) the download reproduces; its own path isn't
    ///     part of the tree.
    /// - Returns: The plan. Keys are taken in sorted order, so the same listing always lays out
    ///   the same way.
    static func make(keys: some Sequence<String>, sizes: [String: Int64] = [:], prefix: String) -> Plan {
        var directories: [[String]] = []
        var seenDirectories = Set<[String]>()
        // What a file can't be called: every folder, then every name a file has taken. Folded,
        // since a volume that ignores case and normalization sees two spellings as one name.
        var taken = Set<String>()
        var skipped: [String] = []
        var candidates: [(key: String, path: [String])] = []

        func addDirectories(_ path: ArraySlice<String>) {
            for end in path.indices {
                let directory = Array(path[...end])
                if seenDirectories.insert(directory).inserted {
                    directories.append(directory)
                    taken.insert(fold(directory))
                }
            }
        }

        for key in keys.sorted() {
            let path = S3Path.leafName(ofKey: key, underPrefix: prefix)
                .split(separator: S3Path.delimiter).map(String.init)
            guard path.allSatisfy(isPlaceable) else {
                skipped.append(key)
                continue
            }
            if key.hasSuffix(S3Path.delimiter) {
                // A folder marker: the folder it stands for, even when nothing is in it. The
                // root's own marker has an empty path and adds nothing.
                addDirectories(path[...])
            } else if path.isEmpty {
                skipped.append(key)
            } else {
                addDirectories(path.dropLast())
                candidates.append((key, path))
            }
        }

        // Every file that can keep its own name does, before any clashing one is numbered — so a
        // numbered name can't take another key's own: of "X.txt", "x 2.txt", and "x.txt", the
        // clashing "x.txt" becomes "x 3.txt" rather than fight "x 2.txt" for its name.
        var files: [File] = []
        var clashing: [(key: String, path: [String])] = []
        for candidate in candidates {
            if taken.insert(fold(candidate.path)).inserted {
                files.append(File(key: candidate.key, path: candidate.path, size: sizes[candidate.key] ?? 0))
            } else {
                clashing.append(candidate)
            }
        }
        for candidate in clashing {
            let parent = Array(candidate.path.dropLast())
            let name = candidate.path[candidate.path.count - 1]
            var counter = 2
            var path: [String]
            repeat {
                path = parent + [FileDestinations.numbered(name, counter)]
                counter += 1
            } while !taken.insert(fold(path)).inserted
            files.append(File(key: candidate.key, path: path, size: sizes[candidate.key] ?? 0))
        }
        return Plan(directories: directories, files: files, skipped: skipped)
    }

    /// The local URL of a path in a plan.
    /// - Parameters:
    ///   - path: A path from the plan, relative to the download's root.
    ///   - root: The download's root folder.
    /// - Returns: The URL below `root`.
    static func url(of path: [String], in root: URL) -> URL {
        path.reduce(root) { $0.appendingPathComponent($1) }
    }

    /// Whether `name` can be used as one component of a local path: anything but the "." and
    /// ".." that would point elsewhere. `name` never holds a "/" — keys are split on it.
    static func isPlaceable(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".."
    }

    /// A path folded the way a case- and normalization-insensitive volume compares names. Only
    /// case needs folding: Swift strings already compare and hash by canonical equivalence.
    private static func fold(_ path: [String]) -> String {
        path.joined(separator: S3Path.delimiter).lowercased()
    }
}
