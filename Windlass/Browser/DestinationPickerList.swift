//
//  DestinationPickerList.swift
//  Windlass
//

import SwiftUI

/// The list body shared by the move and copy destination pickers: loading/error handling, an
/// empty state, and a row per entry. The pickers differ only in their empty-state copy, per-row
/// icon, which rows can be chosen, and what opening a row does — all injected.
///
/// It works like a file dialog's list: a click or the ↑/↓ keys select a row, which then stands
/// for the destination; a double-click or → opens it, and ← goes up a level.
struct DestinationPickerList: View {
    /// The buckets or folders to list.
    let entries: [S3Item]
    /// The row chosen as the destination, if any.
    @Binding var selection: S3Item.ID?
    /// Whether a load is in flight.
    let isLoading: Bool
    /// A user-facing message when the last load failed, or `nil`.
    let loadError: String?
    /// The empty-state title.
    let emptyTitle: String
    /// The empty-state SF Symbol.
    let emptySymbol: String
    /// The empty-state description.
    let emptyDescription: String
    /// The SF Symbol for a given entry's row.
    let icon: (S3Item) -> String
    /// Whether a given entry can neither be chosen nor opened (e.g. a folder being moved into
    /// itself).
    var isDisabled: (S3Item) -> Bool = { _ in false }
    /// Invoked to open an entry.
    let onOpen: (S3Item) -> Void
    /// Invoked to go up a level, or `nil` where there's no level above.
    var onGoUp: (() -> Void)?

    var body: some View {
        AsyncStateView(isLoading: isLoading, errorMessage: loadError) {
            if entries.isEmpty {
                ContentUnavailableView(
                    emptyTitle,
                    systemImage: emptySymbol,
                    description: Text(emptyDescription)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(entries, selection: $selection) { entry in
                    EntryRowLabel(systemImage: icon(entry), title: entry.name)
                        .opacity(isDisabled(entry) ? 0.4 : 1)
                        .selectionDisabled(isDisabled(entry))
                }
                .contextMenu(forSelectionType: S3Item.ID.self) { _ in
                } primaryAction: { ids in
                    if ids.count == 1 { open(ids.first) }
                }
                .onKeyPress(.rightArrow) {
                    open(selection) ? .handled : .ignored
                }
                .onKeyPress(.leftArrow) {
                    guard let onGoUp else { return .ignored }
                    onGoUp()
                    return .handled
                }
            }
        }
    }

    /// Opens the entry `id` names, unless it can't be opened.
    /// - Returns: Whether it was opened.
    @discardableResult
    private func open(_ id: S3Item.ID?) -> Bool {
        guard let id, let entry = entries.first(where: { $0.id == id }), !isDisabled(entry) else { return false }
        onOpen(entry)
        return true
    }
}

/// The line under a destination picker saying where the items would go, so a selected row's
/// part in that is never in doubt.
struct DestinationSummary: View {
    /// Where the items would go, or `nil` while there's nowhere yet.
    let destination: S3Location?
    /// What to say while there's nowhere yet.
    let placeholder: String

    var body: some View {
        Label {
            Text(destination.map { "Into \($0.displayPath)" } ?? placeholder)
                .lineLimit(1)
                .truncationMode(.head)
        } icon: {
            Image(systemName: "arrow.down.to.line")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}
