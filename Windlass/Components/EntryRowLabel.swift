//
//  EntryRowLabel.swift
//  Windlass
//

import SwiftUI

/// The label for a destination-picker row: an accent-colored leading icon, a title,
/// and a trailing chevron, filling the row's width so the whole row is tappable.
struct EntryRowLabel: View {
    let systemImage: String
    let title: String

    var body: some View {
        HStack {
            Image(systemName: systemImage).foregroundStyle(Color.accentColor)
            Text(title)
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }
}
