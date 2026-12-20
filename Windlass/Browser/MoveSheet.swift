//
//  MoveSheet.swift
//  Windlass
//

import SwiftUI

/// A destination-folder picker for moving items within the current bucket. The destination is
/// the folder selected in the list, or with none selected the one being shown, as the line under
/// the list spells out.
struct MoveSheet: View {
    let items: [S3Item]
    /// Where the items are moving out of.
    let source: S3Location
    /// `source`'s bucket, which the move stays within.
    let bucket: String
    let onMove: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(AppEnvironment.self) private var environment
    @State private var model = MoveDestinationModel()
    /// The folder selected in the list, which then stands for the destination.
    @State private var selection: S3Item.ID?

    /// Folders being moved can't be a move target (can't move into themselves).
    private var sourceFolderKeys: Set<String> {
        Set(items.filter { $0.kind == .folder }.map(\.key))
    }

    /// The prefix the items would move into: the selected folder's, or the one shown.
    private var destinationPrefix: String {
        selection.flatMap { id in model.folders.first { $0.id == id } }?.key ?? model.prefix
    }

    /// Where the items would move.
    private var destination: S3Location {
        S3Location(connectionID: source.connectionID, bucket: bucket, prefix: destinationPrefix,
                   memberID: source.memberID)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                BreadcrumbBar(crumbs: crumbs)
                Divider()
                content
                Divider()
                DestinationSummary(destination: destination, placeholder: "")
                Label {
                    Text("Move copies server-side, then deletes the original — S3 has no native move. On providers that bill a minimum storage duration, deleting the source early may cost extra.")
                } icon: {
                    Image(systemName: "info.circle")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
            .frame(width: 480, height: 460)
            .navigationTitle("Move \(Formatters.count(items.count, "Item"))")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Move") {
                        onMove(destinationPrefix)
                        dismiss()
                    }
                    .disabled(!destination.canReceive(items, from: source))
                }
            }
        }
        .task(id: model.prefix) {
            await model.load(bucket: bucket, connectionID: source.connectionID, memberID: source.memberID,
                             using: environment.s3)
        }
        // A selection belongs to the level it was made on.
        .onChange(of: model.prefix) { selection = nil }
    }

    private var crumbs: [Crumb] {
        var result = [
            Crumb(bucket, systemImage: "externaldrive", isCurrent: model.prefix.isEmpty) {
                model.prefix = ""
            }
        ]
        result += Crumb.folderCrumbs(forPrefix: model.prefix) { model.prefix = $0 }
        return result
    }

    private var content: some View {
        DestinationPickerList(
            entries: model.folders,
            selection: $selection,
            isLoading: model.isLoading,
            loadError: model.loadError,
            emptyTitle: "No Subfolders",
            emptySymbol: "folder",
            emptyDescription: "Choose “Move” to move into this folder.",
            icon: { _ in "folder.fill" },
            isDisabled: { sourceFolderKeys.contains($0.key) },
            onOpen: { model.prefix = $0.key },
            onGoUp: model.prefix.isEmpty ? nil : { model.prefix = S3Path.parentPrefix(of: model.prefix) }
        )
    }
}
