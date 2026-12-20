//
//  BrowserView.swift
//  Windlass
//

import SwiftUI
import UniformTypeIdentifiers

/// The middle column: breadcrumb path bar over the object table, with
/// loading/empty/error states and navigation toolbar actions. (Their keyboard shortcuts are in
/// the menu bar — see `BrowserCommands`.)
struct BrowserView: View {
    @Bindable var model: BrowserViewModel
    @Environment(AppEnvironment.self) private var environment
    @Environment(BrowserWindow.self) private var window

    @State private var newFolderName = ""
    @State private var renameTarget: S3Item?
    @State private var renameText = ""
    @State private var deleteTargets: [S3Item]?
    @State private var moveRequest: MoveRequest?
    @State private var copyRequest: CopyRequest?

    /// The lone selected object, if exactly one object is selected (for spacebar
    /// Quick Look).
    private var previewableSelection: S3Item? {
        let selected = model.selectedItems
        guard selected.count == 1, let item = selected.first, item.kind == .object else { return nil }
        return item
    }

    var body: some View {
        @Bindable var window = window

        content
            .navigationTitle(title)
            .navigationSubtitle(subtitle)
            .onKeyPress(.space) {
                guard let item = previewableSelection, let cid = model.location?.connectionID else { return .ignored }
                window.preview.preview(item, connectionID: cid)
                return .handled
            }
            .onDeleteCommand {
                // Buckets aren't deleted from here — as in the context menu, which offers no
                // Delete for them — so they mustn't bring up a confirmation that then does nothing.
                let deletable = model.selectedItems.filter { $0.kind != .bucket }
                if !deletable.isEmpty { deleteTargets = deletable }
            }
            .modifier(WriteActionDialogs(
                model: model,
                transfers: environment.transfers,
                windowID: window.id,
                isCreatingFolder: $window.isCreatingFolder,
                newFolderName: $newFolderName,
                renameTarget: $renameTarget,
                renameText: $renameText,
                deleteTargets: $deleteTargets
            ))
            .toolbar { toolbarContent }
            .searchable(text: $model.searchText, prompt: "Filter")
            // A sheet on this window, rather than a panel that stops the whole app.
            .fileImporter(isPresented: $window.isChoosingUploads, allowedContentTypes: [.item, .directory],
                          allowsMultipleSelection: true) { upload($0) }
            .fileDialogMessage("Choose files or folders to upload to this folder.")
            .fileDialogConfirmationLabel("Upload")
            .sheet(item: $moveRequest) { request in
                MoveSheet(
                    items: request.items,
                    source: request.location,
                    bucket: request.bucket,
                    onMove: {
                        environment.transfers.moveItems(request.items, from: request.location, toPrefix: $0,
                                                        window: window.id)
                    }
                )
            }
            .sheet(item: $copyRequest) { request in
                CopyDestinationPicker(request: request)
            }
    }

    private var content: some View {
        VStack(spacing: 0) {
            if let location = model.location {
                PathBar(
                    location: location,
                    connectionName: model.connectionName,
                    onNavigate: { model.navigate(to: $0) }
                )
                Divider()
            }

            if let notice = model.notice {
                WarningBanner(notice)
                Divider()
            }

            AsyncStateView(
                isLoading: model.loadState == .loading,
                errorMessage: errorMessage,
                retry: { model.refresh() }
            ) {
                table
            }
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { model.goBack() } label: {
                Label("Back", systemImage: "chevron.backward")
            }
            .disabled(!model.canGoBack)
            .help("Back")

            Button { model.goForward() } label: {
                Label("Forward", systemImage: "chevron.forward")
            }
            .disabled(!model.canGoForward)
            .help("Forward")

            Button { model.goUp() } label: {
                Label("Enclosing Folder", systemImage: "chevron.up")
            }
            .disabled(!model.canGoUp)
            .help("Enclosing folder")
        }

        ToolbarItem {
            Button { model.refresh() } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .disabled(model.loadState == .loading)
            .help("Refresh")
        }

        ToolbarSpacer(.fixed)

        ToolbarItem {
            Button { window.isCreatingFolder = true } label: {
                Label("New Folder", systemImage: "folder.badge.plus")
            }
            .disabled(!window.canWrite)
            .help("New folder")
        }

        ToolbarItem {
            Button { window.isChoosingUploads = true } label: {
                Label("Upload", systemImage: "icloud.and.arrow.up")
            }
            .disabled(!window.canWrite)
            .help("Upload files to this folder")
        }

        if environment.transfers.hasTransfers {
            ToolbarSpacer(.fixed)
            ToolbarItem {
                TransfersButton(coordinator: environment.transfers)
            }
        }

        ToolbarSpacer(.fixed)

        ToolbarItem {
            Button { window.isInspectorPresented.toggle() } label: {
                Label("Inspector", systemImage: "sidebar.right")
            }
            .help("Hide or show the Inspector")
        }
    }

    // MARK: Content

    private var table: some View {
        ObjectTable(
            items: model.displayItems,
            selection: $model.selection,
            sortOrder: $model.sortOrder,
            onOpen: { item in
                if item.isContainer {
                    model.open(item)
                } else if let cid = model.location?.connectionID {
                    window.preview.preview(item, connectionID: cid)
                }
            },
            onDownload: { download($0) },
            onRename: { item in
                renameTarget = item
                renameText = item.name
            },
            onMove: { moveRequest = MoveRequest(items: $0, location: model.location) },
            onCopy: { items in
                guard let location = model.location else { return }
                copyRequest = CopyRequest(items: items, from: location, opening: location.connectionID,
                                          store: environment.connections, s3: environment.s3)
            },
            onDelete: { deleteTargets = $0 },
            dragProvider: { item in
                guard let payload = model.dragPayload(for: item) else { return nil }
                // Record the drag so every drop target can judge it synchronously — a
                // `DropDelegate` can't wait on an `NSItemProvider` to decide its badge.
                environment.dragContext.begin(payload)
                return ObjectDragProvider.make(for: item, payload: payload,
                                               connectionID: model.location?.connectionID,
                                               transfers: environment.transfers)
            },
            dropDelegate: { item, isTargeted, springLoader in
                dropDelegate(for: item, isTargeted: isTargeted, springLoader: springLoader)
            }
        )
        .overlay {
            if model.displayItems.isEmpty, model.loadState == .loaded {
                if !model.searchText.isEmpty {
                    // The folder isn't empty — the filter hid everything. Saying "Empty
                    // Folder" here would misreport the folder's contents.
                    ContentUnavailableView.search(text: model.searchText)
                } else {
                    ContentUnavailableView(
                        model.location?.isBucketsRoot == true ? "No Buckets" : "Empty Folder",
                        systemImage: model.location?.isBucketsRoot == true ? "externaldrive" : "folder",
                        description: Text(model.location?.isBucketsRoot == true
                                          ? "This account has no buckets, or the credentials can't list them."
                                          : "There's nothing in this folder yet.")
                    )
                }
            }
        }
        // The background of the current folder: uploads files dropped from Finder. In-app
        // items are refused here — they already live in this folder, so it's a no-op — but
        // the delegate still has to see them, or an object drag would match the file promise
        // it also carries and round-trip through a download.
        //
        // Through the shared modifier like every other target, so it draws the same drop
        // highlight; hand-rolling the `.onDrop` here meant the app's most-used drop target
        // was the one that gave no feedback at all.
        .springLoadedDropTarget(cornerRadius: 0) { isTargeted, springLoader in
            SpringLoadedDropDelegate(
                destination: model.location,
                transfers: environment.transfers,
                dragContext: environment.dragContext,
                windowID: window.id,
                springLoader: springLoader,
                isTargeted: isTargeted
            )
        }
    }

    // MARK: Drag and drop

    /// The drop target for a folder or bucket row. Other rows can't receive items.
    private func dropDelegate(for item: S3Item, isTargeted: Binding<Bool>,
                              springLoader: SpringLoader) -> SpringLoadedDropDelegate? {
        guard let destination = model.dropDestination(for: item) else { return nil }
        return SpringLoadedDropDelegate(
            destination: destination,
            transfers: environment.transfers,
            dragContext: environment.dragContext,
            windowID: window.id,
            springLoader: springLoader,
            isTargeted: isTargeted,
            springLoad: { model.open(item) }
        )
    }

    // MARK: Actions

    private func download(_ item: S3Item) {
        guard let connectionID = model.location?.connectionID else { return }
        environment.transfers.downloadToDownloads(item, connectionID: connectionID)
    }

    /// Uploads what the upload panel returned into the folder being shown.
    private func upload(_ choice: Result<[URL], any Error>) {
        guard let location = model.location, location.bucket != nil else { return }
        switch choice {
        case .success(let urls):
            guard !urls.isEmpty else { return }
            environment.transfers.uploadItems(urls, to: location, window: window.id)
        case .failure(let error):
            environment.transfers.reportFailure(S3Error.message(for: error), fileName: "Upload")
        }
    }

    // MARK: Derived

    private var errorMessage: String? {
        if case .failed(let message) = model.loadState { return message }
        return nil
    }

    private var title: String {
        guard let location = model.location else { return model.connectionName }
        if location.isBucketsRoot { return model.connectionName }
        if location.prefix.isEmpty { return location.bucket ?? model.connectionName }
        return S3Path.breadcrumbs(forPrefix: location.prefix).last?.name ?? (location.bucket ?? "")
    }

    private var subtitle: String {
        guard model.loadState == .loaded else { return "" }
        let noun = model.location?.isBucketsRoot == true ? "bucket" : "item"
        // Counts what the table is showing, so a filtered view doesn't claim the
        // folder's full size.
        guard model.searchText.isEmpty else {
            return "\(Formatters.count(model.displayItems.count, noun)) of \(model.items.count)"
        }
        return Formatters.count(model.items.count, noun)
    }
}
