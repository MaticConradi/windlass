//
//  TempScratch.swift
//  Windlass
//

import Foundation

/// Session-scoped temp storage for files the app hands to other components and can't
/// delete inline — Finder reads a dragged file *after* the drag provider returns, and
/// QuickLook reads a previewed file for as long as its panel is open. Every such file
/// lives under one parent directory that is reaped on the next launch, bounding the
/// leftovers to a single session rather than forever.
nonisolated enum TempScratch {
    /// Parent directory holding all per-use scratch folders.
    static var root: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(AppIdentity.identifier).scratch", isDirectory: true)
    }

    /// Creates a fresh unique directory for one drag or preview.
    /// - Returns: The newly created directory's URL.
    /// - Throws: The file-system error when the directory can't be created, so the caller
    ///   fails with the real cause rather than a confusing write error later.
    static func newDirectory() throws -> URL {
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Removes scratch folders left over from previous sessions. Call once at launch.
    static func reapOldDirectories() {
        try? FileManager.default.removeItem(at: root)
    }
}
