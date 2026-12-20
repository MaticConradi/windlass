//
//  S3Path.swift
//  Windlass
//

import Foundation

/// Pure helpers for treating S3's flat keyspace as a folder hierarchy using a
/// "/" delimiter. No Soto or I/O — kept isolated so it can be unit-tested
/// exhaustively.
nonisolated enum S3Path {
    static let delimiter = "/"

    /// Leaf name of an object key relative to the current folder prefix.
    /// `("photos/cat.jpg", under: "photos/") -> "cat.jpg"`.
    /// - Parameters:
    ///   - key: The full object key.
    ///   - prefix: The folder prefix to strip.
    /// - Returns: The portion of `key` after `prefix`, or `key` unchanged when it doesn't
    ///   start with `prefix`.
    static func leafName(ofKey key: String, underPrefix prefix: String) -> String {
        guard key.hasPrefix(prefix) else { return key }
        return String(key.dropFirst(prefix.count))
    }

    /// Folder name from a common prefix relative to the current prefix.
    /// `("photos/2024/", under: "photos/") -> "2024"`.
    /// - Parameters:
    ///   - commonPrefix: The folder's common prefix (typically ending in "/").
    ///   - prefix: The current folder prefix to strip.
    /// - Returns: The folder's leaf name, with the current prefix and trailing delimiter removed.
    static func folderName(forCommonPrefix commonPrefix: String, underPrefix prefix: String) -> String {
        var name = commonPrefix
        if name.hasPrefix(prefix) { name = String(name.dropFirst(prefix.count)) }
        if name.hasSuffix(delimiter) { name = String(name.dropLast()) }
        return name
    }

    /// The parent of a folder prefix (for "go up").
    /// `"a/b/c/" -> "a/b/"`, `"a/" -> ""`, `"" -> ""`.
    /// - Parameter prefix: The folder prefix to take the parent of.
    /// - Returns: The parent prefix, or "" when `prefix` is at the bucket root or empty.
    static func parentPrefix(of prefix: String) -> String {
        guard !prefix.isEmpty else { return "" }
        var trimmed = prefix
        if trimmed.hasSuffix(delimiter) { trimmed = String(trimmed.dropLast()) }
        guard let range = trimmed.range(of: delimiter, options: .backwards) else { return "" }
        return String(trimmed[..<range.upperBound])
    }

    /// Whether a returned object key is the zero-byte marker for the current
    /// folder itself (which should be hidden from the listing).
    /// - Parameters:
    ///   - key: The listed object key.
    ///   - prefix: The current folder prefix.
    /// - Returns: `true` when `key` is exactly `prefix` (a non-empty folder's own marker).
    static func isFolderMarker(key: String, forPrefix prefix: String) -> Bool {
        !prefix.isEmpty && key == prefix
    }

    /// Joins a folder prefix and a child name into a key, dropping any slashes the name
    /// carries so it can't escape the prefix or double the delimiter.
    /// `join(prefix: "a/", name: "/b/", isFolder: true) -> "a/b/"`.
    /// - Parameters:
    ///   - prefix: The parent folder prefix (may be "" for the bucket root).
    ///   - name: The child object or folder name.
    ///   - isFolder: Whether the result should be a folder prefix (trailing delimiter).
    /// - Returns: The joined key, ending in a delimiter when `isFolder` is `true`.
    static func join(prefix: String, name: String, isFolder: Bool) -> String {
        let clean = name.trimmingCharacters(in: CharacterSet(charactersIn: delimiter))
        return prefix + clean + (isFolder ? delimiter : "")
    }

    /// Whether `name` would contribute nothing to a key once `join` strips it — empty after
    /// removing surrounding whitespace and delimiters. Such a name can't name an object or
    /// folder.
    /// - Parameter name: The user-entered object or folder name.
    /// - Returns: `true` when the name is blank.
    static func isBlank(name: String) -> Bool {
        name.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: delimiter)).isEmpty
    }

    /// Re-roots a key from one folder prefix to another, keeping its relative suffix.
    /// `rebase(key: "a/b/c.txt", from: "a/", to: "x/y/")` → "x/y/b/c.txt".
    /// - Parameters:
    ///   - key: The full object key, expected to start with `from`.
    ///   - from: The prefix to strip from `key`.
    ///   - to: The prefix to prepend to the remaining suffix.
    /// - Returns: The key relocated under `to`; when `key` does not start with `from`,
    ///   `to` prepended to the whole key.
    static func rebase(key: String, from: String, to: String) -> String {
        to + leafName(ofKey: key, underPrefix: from)
    }

    /// The local file a key maps to inside `root`, refusing a key that would escape it. A key is
    /// server-controlled data rather than a safe path — "a/../../x" is a perfectly legal key.
    /// `fileURL(forKey: "a/b/c.txt", underPrefix: "a/", in: root)` → `root/b/c.txt`.
    /// - Parameters:
    ///   - key: The object key, or a leaf name with `prefix` "".
    ///   - prefix: The part of `key` the local tree doesn't reproduce.
    ///   - root: The directory the file belongs in.
    /// - Returns: The file URL, or `nil` when the relative path is empty or has a "." or ".."
    ///   segment.
    static func fileURL(forKey key: String, underPrefix prefix: String, in root: URL) -> URL? {
        let components = leafName(ofKey: key, underPrefix: prefix).split(separator: delimiter).map(String.init)
        guard !components.isEmpty, !components.contains(".."), !components.contains(".") else { return nil }
        return components.reduce(root) { $0.appendingPathComponent($1) }
    }

    /// Breadcrumb segments for a prefix, each paired with its cumulative prefix.
    /// `"a/b/" -> [("a","a/"), ("b","a/b/")]`.
    /// - Parameter prefix: The folder prefix to split into segments.
    /// - Returns: One `(name, prefix)` pair per segment, in order; empty for the bucket root.
    static func breadcrumbs(forPrefix prefix: String) -> [(name: String, prefix: String)] {
        let segments = prefix.split(separator: Character(delimiter), omittingEmptySubsequences: true)
        var cumulative = ""
        return segments.map { segment in
            cumulative += "\(segment)\(delimiter)"
            return (name: String(segment), prefix: cumulative)
        }
    }
}
