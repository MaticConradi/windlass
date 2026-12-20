//
//  CopyDestinationPicker.swift
//  Windlass
//

import SwiftUI

/// A pending copy (or move) to a location the user has yet to choose: the items, where they
/// come from, and the destination picker's state.
///
/// The picker's model is created with the request, so it lives exactly as long as the sheet
/// presented from it — rather than being rebuilt each time SwiftUI re-evaluates the sheet.
struct CopyRequest: Identifiable {
    let id = UUID()
    let items: [S3Item]
    /// Where the items live; its bucket is `nil` when they are buckets.
    let source: S3Location
    /// The connection the picker opens on.
    let initialConnectionID: UUID
    /// The picker's state.
    let destinations: CopyDestinationModel

    /// - Parameters:
    ///   - items: The items to copy.
    ///   - source: Where the items live.
    ///   - connectionID: The connection the picker opens on.
    ///   - store: The saved connections, for the picker to choose from.
    ///   - s3: The shared S3 service, for the picker to browse through.
    init(items: [S3Item], from source: S3Location, opening connectionID: UUID,
         store: ConnectionStore, s3: S3Service) {
        self.items = items
        self.source = source
        initialConnectionID = connectionID
        destinations = CopyDestinationModel(store: store, s3: s3)
    }
}

/// Destination picker for cross-connection copy/move. You always choose a target
/// connection → bucket → folder, then Copy or Move — objects, folders, and whole buckets
/// alike are copied into the chosen destination (a folder keeps its name; a bucket's contents
/// land directly in the chosen folder). The destination is the bucket or folder selected in the
/// list, or with none selected the one being shown, as the line under the list spells out.
///
/// "Move" copies then deletes the source after it verifies. The target is browsed through the
/// shared session pool (see `CopyDestinationModel`), released on dismiss. The transfer itself
/// is a server-side copy where one session serves both ends, and download→upload otherwise
/// (which is what makes cross-provider and cross-account copies work).
struct CopyDestinationPicker: View {
    let request: CopyRequest

    @Environment(\.dismiss) private var dismiss
    @Environment(AppEnvironment.self) private var environment
    @Environment(BrowserWindow.self) private var window
    @State private var confirmingMove = false
    /// The bucket or folder selected in the list, which then stands for the destination.
    @State private var selection: S3Item.ID?

    private var model: CopyDestinationModel { request.destinations }
    private var items: [S3Item] { request.items }

    /// Where the items would go: into the selected bucket or folder, or the one shown.
    private var destination: S3Location? {
        model.destination(choosing: selection.flatMap { id in model.entries.first { $0.id == id } })
    }

    /// Whether the destination can take the items: it must be inside a bucket, and not where
    /// they already are — a move there would copy each item onto itself, then delete it.
    private var canConfirm: Bool {
        destination?.canReceive(items, from: request.source) ?? false
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                connectionRow
                Divider()
                BreadcrumbBar(crumbs: crumbs)
                Divider()
                content
                Divider()
                DestinationSummary(destination: destination, placeholder: "Choose a bucket to copy into.")
            }
            .frame(width: 480, height: 460)
            .navigationTitle("Copy or Move \(Formatters.count(items.count, "Item"))")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .automatic) {
                    Button("Move") { confirmingMove = true }.disabled(!canConfirm)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Copy") { confirm(move: false) }.disabled(!canConfirm)
                }
            }
            .confirmationDialog(
                "Move \(Formatters.count(items.count, "Item"))?",
                isPresented: $confirmingMove, titleVisibility: .visible
            ) {
                Button("Move", role: .destructive) { confirm(move: true) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The originals are deleted after the copy succeeds.")
            }
        }
        .task { await model.select(request.initialConnectionID) }
        // A selection belongs to the level it was made on.
        .onChange(of: model.shownLocation) { selection = nil }
        .onDisappear { Task { [model] in await model.deactivate() } }
    }

    private var connectionRow: some View {
        Picker("Destination", selection: Binding(
            get: { model.selectedConnectionID },
            set: { id in if let id { Task { await model.select(id) } } }
        )) {
            ForEach(model.connections) { connection in
                Label(connection.name, systemImage: connection.preset.symbolName).tag(Optional(connection.id))
            }
        }
        .pickerStyle(.menu)
        .padding(12)
    }

    private var crumbs: [Crumb] {
        var result = [
            Crumb(model.selectedConnection?.name ?? "Connection", systemImage: "server.rack",
                  isCurrent: model.bucket == nil) {
                Task { await model.goToBuckets() }
            }
        ]
        guard let bucket = model.bucket else { return result }
        result.append(
            Crumb(bucket, systemImage: "externaldrive", isCurrent: model.prefix.isEmpty) {
                Task { await model.navigate(toPrefix: "") }
            }
        )
        result += Crumb.folderCrumbs(forPrefix: model.prefix) { prefix in
            Task { await model.navigate(toPrefix: prefix) }
        }
        return result
    }

    private var content: some View {
        DestinationPickerList(
            entries: model.entries,
            selection: $selection,
            isLoading: model.isLoading,
            loadError: model.loadError,
            emptyTitle: model.bucket == nil ? "No Buckets" : "No Subfolders",
            emptySymbol: model.bucket == nil ? "externaldrive" : "folder",
            emptyDescription: model.bucket == nil
                ? "Choose a connection, then a destination bucket."
                : "Choose “Copy” to copy into this folder.",
            icon: { $0.kind == .bucket ? "externaldrive.fill" : "folder.fill" },
            onOpen: { entry in
                Task {
                    if entry.kind == .bucket { await model.openBucket(entry) }
                    else { await model.openFolder(entry) }
                }
            },
            onGoUp: model.bucket == nil ? nil : { Task { await model.goUp() } }
        )
    }

    private func confirm(move: Bool) {
        guard let destination else { return }
        environment.transfers.transfer(items, from: request.source, to: destination, move: move,
                                       window: window.id)
        dismiss()
    }
}
