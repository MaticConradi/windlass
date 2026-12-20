//
//  Clipboard.swift
//  Windlass
//

import AppKit

/// The general pasteboard, wrapped for plain-text copies.
enum Clipboard {
    /// Replaces the pasteboard contents with `string`.
    /// - Parameter string: The text to place on the pasteboard.
    static func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}
