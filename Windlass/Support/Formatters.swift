//
//  Formatters.swift
//  Windlass
//

import Foundation
import UniformTypeIdentifiers

/// Shared display formatting for browser rows. Pure and `nonisolated` so it can be
/// used from value types and off-main contexts as well as from views.
nonisolated enum Formatters {
    /// A byte count formatted for display (e.g. "1.2 MB").
    /// - Parameter bytes: The size in bytes, or `nil` when unknown.
    /// - Returns: The formatted size, or an em dash when `bytes` is `nil`.
    static func size(_ bytes: Int64?) -> String {
        guard let bytes else { return "—" }
        return bytes.formatted(.byteCount(style: .file))
    }

    /// A date formatted for display (abbreviated date + short time).
    /// - Parameter date: The date, or `nil` when unknown.
    /// - Returns: The formatted date, or an em dash when `date` is `nil`.
    static func date(_ date: Date?) -> String {
        guard let date else { return "—" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    /// The SF Symbol name for an item's row icon, chosen by kind and (for objects) extension.
    /// - Parameter item: The item to pick an icon for.
    /// - Returns: An SF Symbol name.
    static func icon(for item: S3Item) -> String {
        switch item.kind {
        case .bucket: return "externaldrive"
        case .folder: return "folder.fill"
        case .object: return iconForObject(name: item.name)
        }
    }

    /// A count paired with its noun, pluralized by a trailing "s":
    /// `count(1, "Item")` → "1 Item", `count(3, "Item")` → "3 Items".
    /// - Parameters:
    ///   - count: The number of things.
    ///   - singular: The singular noun.
    /// - Returns: `"<count> <noun>"` with the noun pluralized when `count != 1`.
    static func count(_ count: Int, _ singular: String) -> String {
        "\(count) \(singular)\(plural(count))"
    }

    /// The plural suffix for `count` — "" for one, "s" otherwise — for use inside a
    /// larger string, e.g. `"Bucket\(Formatters.plural(n))"`.
    /// - Parameter count: The number of things.
    /// - Returns: An empty string when `count == 1`, otherwise "s".
    static func plural(_ count: Int) -> String {
        count == 1 ? "" : "s"
    }

    /// A short label for a set of items: the single item's name when there's exactly
    /// one, otherwise a count like "3 items".
    /// - Parameter items: The items to label.
    /// - Returns: The sole item's name, or "<count> items".
    static func itemsLabel(_ items: [S3Item]) -> String {
        items.count == 1 ? items[0].name : count(items.count, "item")
    }

    /// A running-count progress line, e.g. "Copied 3 of 12".
    /// - Parameters:
    ///   - verb: The past-tense action, e.g. "Copied", "Deleted", "Uploaded".
    ///   - done: The one-based count of items processed so far.
    ///   - total: The total number of items.
    /// - Returns: `"<verb> <done> of <total>"`.
    static func progress(_ verb: String, done: Int, of total: Int) -> String {
        "\(verb) \(done) of \(total)"
    }

    /// An object's ETag with any surrounding double quotes stripped, for display and copying.
    /// - Parameter eTag: The raw ETag as returned by the provider (usually quoted).
    /// - Returns: The ETag without surrounding double quotes.
    static func eTag(_ eTag: String) -> String {
        eTag.replacingOccurrences(of: "\"", with: "")
    }

    /// The MIME type inferred from a filename's extension.
    /// - Parameter pathExtension: A filename extension without the leading dot, e.g. "png".
    /// - Returns: The preferred MIME type for the extension, or `nil` when it is empty or unrecognized.
    static func mimeType(forPathExtension pathExtension: String) -> String? {
        UTType(filenameExtension: pathExtension)?.preferredMIMEType
    }

    private static func iconForObject(name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "jpg", "jpeg", "png", "gif", "heic", "webp", "bmp", "tiff", "svg":
            return "photo"
        case "mp4", "mov", "m4v", "avi", "mkv", "webm":
            return "film"
        case "mp3", "wav", "aac", "flac", "m4a", "ogg":
            return "music.note"
        case "zip", "gz", "tar", "tgz", "rar", "7z", "bz2":
            return "doc.zipper"
        case "pdf":
            return "doc.richtext"
        case "txt", "md", "rtf", "log":
            return "doc.text"
        case "json", "xml", "yaml", "yml", "html", "css", "js", "ts", "swift", "py", "sh", "c", "cpp", "h", "java", "go", "rb":
            return "chevron.left.forwardslash.chevron.right"
        default:
            return "doc"
        }
    }
}
