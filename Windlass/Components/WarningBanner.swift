//
//  WarningBanner.swift
//  Windlass
//

import SwiftUI

/// A full-width inline warning strip: a triangle icon, a secondary message, and a faint
/// orange tint. Used for non-fatal notices such as a restricted bucket listing or disabled
/// persistence.
struct WarningBanner: View {
    /// The message shown beside the warning icon.
    let message: String
    /// The message's font — `.caption` in tighter columns like the sidebar.
    let font: Font

    /// Creates a warning banner.
    /// - Parameters:
    ///   - message: The text shown beside the warning icon.
    ///   - font: The message's font (defaults to `.callout`).
    init(_ message: String, font: Font = .callout) {
        self.message = message
        self.font = font
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(font)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.orange.opacity(0.1))
    }
}
