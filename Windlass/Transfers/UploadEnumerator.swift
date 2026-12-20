//
//  UploadEnumerator.swift
//  Windlass
//

import Foundation
import os

/// A local file selected for upload, paired with the object key it is written to.
nonisolated struct UploadEntry: Sendable, Equatable {
    /// The file on disk.
    let url: URL
    /// The object key the file is uploaded to.
    let key: String
    /// The file's size in bytes.
    let size: Int64
}

/// Expansion of a picked or dropped local URL into the concrete files an upload writes.
nonisolated enum UploadEnumerator {
    /// The regular files under `topURL`, keyed by `prefix` joined with each file's path
    /// relative to `topURL`'s parent — so uploading a folder reproduces the folder itself,
    /// not just its contents. Hidden files are skipped.
    ///
    /// Packages are walked like any other directory: S3 can't store a directory as one
    /// opaque file, so skipping their descendants would upload nothing at all for an `.app`
    /// or `.rtfd` — or, worse, only their loose top-level files.
    /// - Parameters:
    ///   - topURL: The picked or dropped file or folder.
    ///   - prefix: The destination folder prefix; "" uploads to the bucket root.
    /// - Returns: One entry per regular file found, empty when `topURL` can't be enumerated.
    static func entries(topURL: URL, prefix: String) -> [UploadEntry] {
        let parent = topURL.deletingLastPathComponent()
        guard let enumerator = FileManager.default.enumerator(
            at: topURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var result: [UploadEntry] = []
        var skipped = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true else {
                // Directories are expected here (S3 needs no placeholder objects for them);
                // anything else is a symlink, socket, or device we can't upload.
                if values?.isRegularFile == false, !fileURL.hasDirectoryPath { skipped += 1 }
                continue
            }
            result.append(UploadEntry(
                url: fileURL,
                key: prefix + relativePath(of: fileURL, from: parent),
                size: Int64(values?.fileSize ?? 0)
            ))
        }
        if skipped > 0 {
            logger.notice("upload: skipped \(skipped) non-regular file(s) under \(topURL.lastPathComponent, privacy: .public)")
        }
        return result
    }

    private static let logger = Logger(category: "transfers")

    /// `url`'s path relative to `base`, joined with "/".
    /// - Parameters:
    ///   - url: The file to describe.
    ///   - base: The directory to describe `url` relative to.
    /// - Returns: The relative path, or `url`'s trailing components when it is not under
    ///   `base` — the component counts are compared, not the paths themselves.
    static func relativePath(of url: URL, from base: URL) -> String {
        let baseComponents = base.standardizedFileURL.pathComponents
        let urlComponents = url.standardizedFileURL.pathComponents
        return urlComponents.dropFirst(baseComponents.count).joined(separator: "/")
    }

    /// `url`'s size in bytes, or 0 when it can't be read.
    /// - Parameter url: The file to measure.
    /// - Returns: The size in bytes.
    static func fileSize(of url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
}
