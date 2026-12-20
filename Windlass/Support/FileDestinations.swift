//
//  FileDestinations.swift
//  Windlass
//

import Foundation

/// Helpers for choosing where downloaded files land.
enum FileDestinations {
    /// The user's Downloads folder (sandbox-mapped), falling back to a temp dir.
    static var downloads: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    /// A non-colliding URL for `fileName` in `directory` (`name 2.ext`, …).
    /// - Parameters:
    ///   - fileName: The preferred file name.
    ///   - directory: The directory the file goes in.
    ///   - reserved: URLs to treat as taken although nothing exists there yet — e.g. the
    ///     destinations of downloads that are queued but haven't started writing.
    ///   - isDirectory: Whether the name is for a folder, whose name has no extension to keep.
    /// - Returns: The first URL that neither exists on disk nor is in `reserved`. Reserved names
    ///   are compared ignoring case, as the file system usually does: "README.md" and "Readme.md"
    ///   would be the same file.
    static func unique(_ fileName: String, in directory: URL, reserved: Set<URL> = [],
                       isDirectory: Bool = false) -> URL {
        let fileManager = FileManager.default
        let reservedPaths = Set(reserved.map { $0.standardizedFileURL.path.lowercased() })
        func isTaken(_ url: URL) -> Bool {
            reservedPaths.contains(url.standardizedFileURL.path.lowercased())
                || fileManager.fileExists(atPath: url.path)
        }

        var candidate = directory.appendingPathComponent(fileName)
        var counter = 2
        while isTaken(candidate) {
            candidate = directory.appendingPathComponent(numbered(fileName, counter, isDirectory: isDirectory))
            counter += 1
        }
        return candidate
    }

    /// `fileName` with `counter` added the way Finder numbers a copy: before a file's extension
    /// ("report 2.pdf"), or at the end of a folder's name or an extensionless one ("photos 2").
    /// - Parameters:
    ///   - fileName: The name to number.
    ///   - counter: The number to add.
    ///   - isDirectory: Whether the name is a folder's, whose dots don't start an extension —
    ///     "example.com" becomes "example.com 2", not "example 2.com".
    /// - Returns: The numbered name.
    nonisolated static func numbered(_ fileName: String, _ counter: Int, isDirectory: Bool = false) -> String {
        let ext = isDirectory ? "" : (fileName as NSString).pathExtension
        guard !ext.isEmpty else { return "\(fileName) \(counter)" }
        return "\((fileName as NSString).deletingPathExtension) \(counter).\(ext)"
    }
}
