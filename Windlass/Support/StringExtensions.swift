//
//  StringExtensions.swift
//  Windlass
//

import Foundation

extension String {
    /// Whitespace-trimmed copy, used when normalizing user input across the app.
    /// `nonisolated` so the `Sendable` data models can call it off the main actor.
    nonisolated var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
