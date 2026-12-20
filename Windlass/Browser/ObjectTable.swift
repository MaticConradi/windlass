//
//  ObjectTable.swift
//  Windlass
//

import SwiftUI

/// The Finder-like object list: sortable Name / Size / Date Modified / Kind
/// columns, multi-select, double-click to open, and a context menu.
///
/// Uses the table's built-in `contextMenu(forSelectionType:)` (a single menu for
/// the whole table) and `primaryAction` (native double-click / Return) rather
/// than a per-row `.contextMenu` and per-cell tap gesture — both of which make
/// large listings sluggish and steal clicks from the table's own selection.
struct ObjectTable: View {
    let items: [S3Item]
    @Binding var selection: Set<S3Item.ID>
    @Binding var sortOrder: [KeyPathComparator<S3Item>]
    let onOpen: (S3Item) -> Void
    let onDownload: (S3Item) -> Void
    let onRename: (S3Item) -> Void
    let onMove: ([S3Item]) -> Void
    let onCopy: ([S3Item]) -> Void
    let onDelete: ([S3Item]) -> Void
    /// Drag provider for a row (Finder file/directory promise + in-app payload).
    let dragProvider: (S3Item) -> NSItemProvider?
    /// Builds the drop delegate for a row that can receive items (folders and buckets),
    /// or nil for a row that can't. The per-row highlight and dwell timer are owned by the
    /// cell and handed in, since a `DropDelegate` is a struct rebuilt on every render.
    let dropDelegate: (S3Item, Binding<Bool>, SpringLoader) -> SpringLoadedDropDelegate?

    var body: some View {
        Table(of: S3Item.self, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name) { item in
                nameCell(item)
            }
            .width(min: 220, ideal: 340)

            TableColumn("Size", value: \.sortSize) { item in
                Text(item.isContainer ? "—" : Formatters.size(item.size))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .width(min: 70, ideal: 90)

            TableColumn("Date Modified", value: \.sortDate) { item in
                Text(Formatters.date(item.lastModified))
                    .foregroundStyle(.secondary)
            }
            .width(min: 130, ideal: 170)

            TableColumn("Kind", value: \.typeDescription) { item in
                Text(item.typeDescription)
                    .foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 110)
        } rows: {
            ForEach(items) { item in
                row(for: item)
            }
        }
        .contextMenu(forSelectionType: S3Item.ID.self) { ids in
            menu(for: ids)
        } primaryAction: { ids in
            if let item = singleItem(in: ids) { onOpen(item) }
        }
    }

    /// Drag is attached at the *row* level, not the cell. Cell-level `.onDrag`/
    /// `.draggable` competes with the table's own click-to-select gesture, which
    /// makes single-click selection flaky on macOS (a click with any micro-movement
    /// starts—then abandons—a drag and deselects the row). Row-level drag is the
    /// table's native mechanism, so selection stays reliable; it also makes the
    /// whole row, not just the name label, the drag handle.
    ///
    /// Every kind uses `.itemProvider` so a mixed selection produces one coherent drag —
    /// objects, folders, and buckets all carry a Finder promise plus the in-app payload.
    /// (`.draggable` would only carry the latter, so a folder couldn't reach Finder.)
    private func row(for item: S3Item) -> some TableRowContent<S3Item> {
        TableRow(item).itemProvider { dragProvider(item) }
    }

    /// Drops go on the *cell*, unlike drags. `TableRowContent.dropDestination` hands back
    /// only the dropped items — no enter/exit and no proposal — so it can't highlight a row,
    /// spring-load it, or show copy-vs-move. A cell is a plain `View`, so it gets the full
    /// `DropDelegate`. Drops don't compete with the table's click gesture the way drags do.
    private func nameCell(_ item: S3Item) -> some View {
        NameCell(item: item, dropDelegate: dropDelegate)
    }

    @ViewBuilder
    private func menu(for ids: Set<S3Item.ID>) -> some View {
        let selected = items.filter { ids.contains($0.id) }
        if selected.count == 1, let item = selected.first {
            switch item.kind {
            case .object:
                Button("Download") { onDownload(item) }
                ObjectClipboardButtons(item: item)
            case .folder:
                Button("Open") { onOpen(item) }
                Button("Download") { onDownload(item) }
            case .bucket:
                Button("Open") { onOpen(item) }
                Button("Download") { onDownload(item) }
                Button("Copy S3 URI") { Clipboard.copy(item.s3URI) }
            }
            Button("Copy Name") { Clipboard.copy(item.name) }
            Divider()
            if item.kind == .bucket {
                Button("Copy to Another Connection…") { onCopy([item]) }
            } else {
                Button("Rename…") { onRename(item) }
                Button("Move to…") { onMove([item]) }
                Button("Copy to Another Connection…") { onCopy([item]) }
                Button("Delete", role: .destructive) { onDelete([item]) }
            }
        } else if !selected.isEmpty {
            // A multi-selection can still hold just one object or one movable item, so every
            // count goes through `Formatters.count`.
            let objects = selected.filter { $0.kind == .object }
            let buckets = selected.filter { $0.kind == .bucket }
            let movable = selected.filter { $0.kind != .bucket }
            Button("Download \(Formatters.count(selected.count, "Item"))") { selected.forEach(onDownload) }
            if !objects.isEmpty {
                Button("Copy \(Formatters.count(objects.count, "Key"))") {
                    Clipboard.copy(objects.map(\.key).joined(separator: "\n"))
                }
                Button("Copy \(Formatters.count(objects.count, "S3 URI"))") {
                    Clipboard.copy(objects.map(\.s3URI).joined(separator: "\n"))
                }
            }
            Button("Copy \(Formatters.count(selected.count, "Name"))") {
                Clipboard.copy(selected.map(\.name).joined(separator: "\n"))
            }
            if !movable.isEmpty {
                let count = Formatters.count(movable.count, "Item")
                Divider()
                Button("Move \(count)…") { onMove(movable) }
                Button("Copy \(count) to Another Connection…") { onCopy(movable) }
                Button("Delete \(count)", role: .destructive) { onDelete(movable) }
            }
            if !buckets.isEmpty {
                Divider()
                Button("Copy \(Formatters.count(buckets.count, "Bucket")) to Another Connection…") { onCopy(buckets) }
            }
        }
    }

    /// The one item `ids` names, or `nil` when it names none or several — of which a `Set`
    /// would hand back an arbitrary one to open.
    private func singleItem(in ids: Set<S3Item.ID>) -> S3Item? {
        guard ids.count == 1, let id = ids.first else { return nil }
        return items.first { $0.id == id }
    }
}

/// The Name column's cell, and — for folders and buckets — the row's drop target.
///
/// Owns the two pieces of per-row state a `DropDelegate` can't hold itself: whether the drag
/// is currently over this row, and the dwell timer that opens it.
private struct NameCell: View {
    let item: S3Item
    let dropDelegate: (S3Item, Binding<Bool>, SpringLoader) -> SpringLoadedDropDelegate?

    var body: some View {
        label.springLoadedDropTarget(cornerRadius: 5) { isTargeted, springLoader in
            dropDelegate(item, isTargeted, springLoader)
        }
    }

    private var label: some View {
        HStack(spacing: 6) {
            Image(systemName: Formatters.icon(for: item))
                .foregroundStyle(item.isContainer ? Color.accentColor : .secondary)
                .frame(width: 18)
            Text(item.name).lineLimit(1)
            // Claim the full cell width so the drop target is the whole Name column, not
            // just the text — dropping onto the gap after a short name still lands.
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

#if DEBUG
#Preview("Object Table") {
    ObjectTable(
        items: Fixtures.items,
        selection: .constant([]),
        sortOrder: .constant([KeyPathComparator(\S3Item.name)]),
        onOpen: { _ in },
        onDownload: { _ in },
        onRename: { _ in },
        onMove: { _ in },
        onCopy: { _ in },
        onDelete: { _ in },
        dragProvider: { _ in nil },
        dropDelegate: { _, _, _ in nil }
    )
    .frame(width: 640, height: 320)
}
#endif
