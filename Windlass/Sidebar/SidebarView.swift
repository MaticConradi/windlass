//
//  SidebarView.swift
//  Windlass
//

import SwiftUI

/// The connections sidebar: lists saved connections, supports add/edit/
/// duplicate/remove, and drives the window's active-connection selection.
struct SidebarView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(BrowserWindow.self) private var window
    /// The add/edit sheet's model, created when the sheet is requested and dropped when it closes.
    @State private var editor: ConnectionEditorViewModel?
    /// Items dropped onto a connection, awaiting a destination in it.
    @State private var copyDrop: CopyRequest?
    @State private var connectionToRemove: Connection?
    /// Set when duplicating fails, so the action reports itself instead of doing nothing.
    @State private var duplicateError: String?

    var body: some View {
        @Bindable var window = window

        List(selection: $window.activeConnectionID) {
            Section("Connections") {
                ForEach(environment.connections.connections) { connection in
                    ConnectionRow(
                        connection: connection,
                        onEdit: { presentEditor(.edit(connection)) },
                        onDrop: { payload in
                            copyDrop = CopyRequest(items: payload.s3Items, from: payload.sourceLocation,
                                                   opening: connection.id,
                                                   store: environment.connections, s3: environment.s3)
                        },
                        onRemove: { connectionToRemove = connection },
                        onDuplicate: {
                            do {
                                try environment.connections.duplicate(connection)
                            } catch {
                                duplicateError = S3Error.message(for: error)
                            }
                        }
                    )
                    .tag(connection.id)
                }
            }
        }
        .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        .safeAreaInset(edge: .bottom) {
            if environment.connections.persistDisabled {
                WarningBanner(
                    "Connection changes can’t be saved this session and won’t persist after you quit.",
                    font: .caption
                )
            }
        }
        .overlay {
            if environment.connections.connections.isEmpty {
                ContentUnavailableView {
                    Label("No Connections", systemImage: "externaldrive.badge.plus")
                } description: {
                    Text("Add an S3-compatible connection to get started.")
                } actions: {
                    Button("Add Connection…") { presentEditor(.create) }
                }
            }
        }
        .toolbar {
            ToolbarItem {
                Button { presentEditor(.create) } label: {
                    Label("Add Connection", systemImage: "plus")
                }
            }
        }
        .sheet(item: $editor) { model in
            ConnectionEditorView(model: model)
        }
        .sheet(item: $copyDrop) { request in
            CopyDestinationPicker(request: request)
        }
        .confirmationDialog(
            "Remove Connection",
            isPresented: .isPresent($connectionToRemove),
            presenting: connectionToRemove
        ) { connection in
            Button("Remove", role: .destructive) {
                // Every window showing it — this one included — is turned away from it.
                environment.removeConnection(connection)
                connectionToRemove = nil
            }
            Button("Cancel", role: .cancel) { connectionToRemove = nil }
        } message: { connection in
            Text("Remove “\(connection.name)”? Its saved credentials will be deleted from your Keychain. Nothing in your buckets is affected.")
        }
        .alert("Couldn't Duplicate Connection", isPresented: .isPresent($duplicateError)) {
            Button("OK", role: .cancel) { duplicateError = nil }
        } message: {
            Text(duplicateError ?? "")
        }
    }

    /// Opens the add/edit sheet on a fresh model for `mode`.
    private func presentEditor(_ mode: ConnectionEditorViewModel.Mode) {
        let environment = environment
        editor = ConnectionEditorViewModel(
            mode: mode, store: environment.connections, s3: environment.s3, settings: environment.settings,
            onSave: { connection in Task { await environment.connectionSaved(connection) } }
        )
    }
}

/// One connection in the sidebar, and a drop target for items dragged from the browser.
///
/// A connection isn't a destination on its own — there's no bucket yet — so a plain drop
/// opens the destination picker seeded to it. Holding the drag here instead spring-loads the
/// connection into the browser, so the items can be dropped on an exact folder within it.
private struct ConnectionRow: View {
    let connection: Connection
    let onEdit: () -> Void
    let onDrop: (S3ItemDragPayload) -> Void
    let onRemove: () -> Void
    let onDuplicate: () -> Void

    @Environment(AppEnvironment.self) private var environment
    @Environment(BrowserWindow.self) private var window

    var body: some View {
        Label {
            Text(connection.name)
        } icon: {
            if connection.hasUnknownProvider {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
            } else {
                Image(systemName: connection.preset.symbolName)
            }
        }
        // Fill the row so the drop target is the whole width, not just the label's bounds.
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .help(connection.hasUnknownProvider
              ? "This connection uses a provider that is no longer available (\(connection.preset.id)). Edit it to pick a current provider."
              : "")
        .contextMenu {
            Button("Edit…", action: onEdit)
            Button("Go to Root") {
                if window.activeConnectionID == connection.id {
                    window.browser.goHome(connection)
                } else {
                    window.activeConnectionID = connection.id
                }
            }
            Button("Duplicate", action: onDuplicate)
            Divider()
            Button("Remove", role: .destructive, action: onRemove)
        }
        .springLoadedDropTarget(cornerRadius: 6, types: FileDropSupport.inAppOnlyTypes) { isTargeted, springLoader in
            SpringLoadedDropDelegate(
                destination: nil,
                acceptsFiles: false,
                transfers: environment.transfers,
                dragContext: environment.dragContext,
                windowID: window.id,
                springLoader: springLoader,
                isTargeted: isTargeted,
                springLoad: { window.activeConnectionID = connection.id },
                handlePayload: { payload in
                    onDrop(payload)
                    return true
                }
            )
        }
    }
}
