//
//  InspectorView.swift
//  Windlass
//

import SwiftUI

/// Trailing inspector: details for the current browser selection, including
/// on-demand `headObject` metadata and Quick Look / Download actions.
struct InspectorView: View {
    let model: BrowserViewModel
    @Environment(AppEnvironment.self) private var environment
    @Environment(BrowserWindow.self) private var window
    @State private var metadataModel = ObjectMetadataModel()

    var body: some View {
        let selected = model.selectedItems
        Group {
            if selected.isEmpty {
                ContentUnavailableView(
                    "No Selection",
                    systemImage: "info.circle",
                    description: Text("Select an item to see its details.")
                )
            } else if selected.count == 1, let item = selected.first {
                singleDetail(item)
            } else {
                multiDetail(selected)
            }
        }
    }

    private func singleDetail(_ item: S3Item) -> some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: Formatters.icon(for: item))
                        .font(.system(size: 28))
                        .foregroundStyle(item.isContainer ? Color.accentColor : .secondary)
                        .frame(width: 40)
                    VStack(alignment: .leading) {
                        Text(item.name).font(.headline).lineLimit(2)
                        Text(item.typeDescription).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }

            if item.kind == .object {
                Section {
                    Button {
                        preview(item)
                    } label: {
                        Label("Quick Look", systemImage: "eye")
                    }
                    Button {
                        download([item])
                    } label: {
                        Label("Download", systemImage: "arrow.down.circle")
                    }
                    ObjectClipboardButtons(item: item)
                }
            } else {
                Section {
                    Button {
                        download([item])
                    } label: {
                        Label("Download", systemImage: "arrow.down.circle")
                    }
                }
            }

            Section("Details") {
                if !item.isContainer {
                    LabeledContent("Size", value: Formatters.size(item.size))
                }
                LabeledContent("Modified", value: Formatters.date(item.lastModified))
                if let storageClass = item.storageClass {
                    LabeledContent("Storage class", value: storageClass)
                }
                if let contentType = metadataModel.metadata?.headers.contentType {
                    LabeledContent("Content type", value: contentType)
                }
                if let encoding = metadataModel.metadata?.headers.contentEncoding {
                    LabeledContent("Encoding", value: encoding)
                }
                if let error = metadataModel.error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let eTag = item.eTag {
                    let cleanETag = Formatters.eTag(eTag)
                    LabeledContent("ETag") {
                        HStack(spacing: 4) {
                            Text(cleanETag)
                                .font(.callout.monospaced())
                                .textSelection(.enabled)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Button {
                                Clipboard.copy(cleanETag)
                            } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .buttonStyle(.borderless)
                            .help("Copy ETag")
                        }
                    }
                }
            }

            if let userMetadata = metadataModel.metadata?.headers.metadata, !userMetadata.isEmpty {
                Section("Metadata") {
                    ForEach(userMetadata.sorted(by: { $0.key < $1.key }), id: \.key) { pair in
                        LabeledContent(pair.key, value: pair.value)
                    }
                }
            }

            if item.kind == .object {
                Section("Key") {
                    Text(item.key)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
        .task(id: item.id) {
            await metadataModel.load(item, connectionID: connectionID,
                                     memberID: model.location?.memberID, using: environment.s3)
        }
    }

    private func multiDetail(_ items: [S3Item]) -> some View {
        let objects = items.filter { $0.kind == .object }
        let totalSize = objects.compactMap(\.size).reduce(0, +)
        return Form {
            Section {
                LabeledContent("Selected", value: Formatters.count(items.count, "item"))
                if !objects.isEmpty {
                    LabeledContent("Total size", value: Formatters.size(totalSize))
                }
            }
            Section {
                Button {
                    download(items)
                } label: {
                    Label("Download \(Formatters.count(items.count, "Item"))",
                          systemImage: "arrow.down.circle")
                }
            }
        }
        .formStyle(.grouped)
    }

    /// The connection the current selection belongs to, or `nil` when nothing is browsed.
    private var connectionID: UUID? { model.location?.connectionID }

    /// Opens `item` in Quick Look, if there's an active connection.
    /// - Parameter item: The object to preview.
    private func preview(_ item: S3Item) {
        guard let connectionID else { return }
        window.preview.preview(item, connectionID: connectionID)
    }

    /// Downloads `items` to the Downloads folder, if there's an active connection.
    /// - Parameter items: The objects, folders, and/or buckets to download.
    private func download(_ items: [S3Item]) {
        guard let connectionID else { return }
        items.forEach { environment.transfers.downloadToDownloads($0, connectionID: connectionID) }
    }
}
