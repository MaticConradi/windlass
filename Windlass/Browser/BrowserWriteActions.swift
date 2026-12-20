//
//  BrowserWriteActions.swift
//  Windlass
//

import SwiftUI

/// A pending "move": the selected items and the bucket location they are moving out of.
///
/// The location is captured when the move is requested rather than read when the sheet
/// builds, so the sheet always has one — a builder that produced no view would still
/// present an empty, chrome-less panel with no way to dismiss it.
struct MoveRequest: Identifiable {
    let id = UUID()
    let items: [S3Item]
    let location: S3Location
    let bucket: String

    /// Creates a move request, or `nil` when `location` names no bucket so no sheet is shown.
    /// - Parameters:
    ///   - items: The items to move.
    ///   - location: The location the items are moving out of.
    init?(items: [S3Item], location: S3Location?) {
        guard let location, let bucket = location.bucket else { return nil }
        self.items = items
        self.location = location
        self.bucket = bucket
    }
}

/// The write-action prompts (new folder / rename / delete / upload conflicts /
/// errors) as a single modifier, kept out of `BrowserView.body` so the
/// type-checker isn't handed one giant modifier chain.
struct WriteActionDialogs: ViewModifier {
    @Bindable var model: BrowserViewModel
    let transfers: TransferCoordinator
    /// The window these dialogs belong to: it shows only the conflict prompts of operations
    /// started in it.
    let windowID: UUID
    @Binding var isCreatingFolder: Bool
    @Binding var newFolderName: String
    @Binding var renameTarget: S3Item?
    @Binding var renameText: String
    @Binding var deleteTargets: [S3Item]?

    func body(content: Content) -> some View {
        content
            // Each button answers the request it was shown for, by id, and a close is only
            // reported — `ConflictPrompts` decides afterwards whether it was an answer or a
            // cancel, so the order SwiftUI runs the two in doesn't matter.
            .confirmationDialog(
                "Some Files Already Exist",
                isPresented: Binding(
                    get: { transfers.pendingConflict?.windowID == windowID },
                    set: { if !$0 { transfers.conflictPromptClosed() } }
                ),
                presenting: transfers.pendingConflict
            ) { request in
                Button("Replace \(request.conflictCount) Conflicting") {
                    transfers.resolveConflict(request.id, with: .replaceConflicts)
                }
                Button("Skip \(request.conflictCount) Conflicting") {
                    transfers.resolveConflict(request.id, with: .skipConflicts)
                }
                Button("Cancel", role: .cancel) {
                    transfers.resolveConflict(request.id, with: .cancel)
                }
            } message: { request in
                Text("\(request.conflictCount) of \(Formatters.count(request.totalCount, "file")) already exist at this location.")
            }
            .alert("New Folder", isPresented: $isCreatingFolder) {
                TextField("Name", text: $newFolderName)
                Button("Create") {
                    let name = newFolderName.trimmed
                    newFolderName = ""
                    if !name.isEmpty { model.createFolder(named: name) }
                }
                Button("Cancel", role: .cancel) { newFolderName = "" }
            } message: {
                Text("Create a folder in the current location.")
            }
            .alert(
                "Rename",
                isPresented: .isPresent($renameTarget),
                presenting: renameTarget
            ) { item in
                TextField("Name", text: $renameText)
                Button("Rename") {
                    let newName = renameText.trimmed
                    if !newName.isEmpty, newName != item.name, let location = model.location {
                        transfers.renameItem(item, to: newName, in: location, window: windowID)
                    }
                    renameTarget = nil
                }
                Button("Cancel", role: .cancel) { renameTarget = nil }
            } message: { item in
                Text("Rename “\(item.name)”.")
            }
            .confirmationDialog(
                "Delete",
                isPresented: .isPresent($deleteTargets),
                presenting: deleteTargets
            ) { targets in
                Button("Delete", role: .destructive) {
                    if let location = model.location {
                        transfers.deleteItems(targets, in: location)
                    }
                    deleteTargets = nil
                }
                Button("Cancel", role: .cancel) { deleteTargets = nil }
            } message: { targets in
                Text(Self.deleteMessage(for: targets))
            }
            .alert(
                "Operation Failed",
                isPresented: .isPresent($model.operationError)
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.operationError ?? "")
            }
    }

    private static func deleteMessage(for items: [S3Item]) -> String {
        if items.count == 1, let item = items.first {
            if item.isContainer {
                return "Delete the folder “\(item.name)” and everything inside it? This can’t be undone."
            }
            return "Delete “\(item.name)”? This can’t be undone."
        }
        return "Delete \(items.count) items? This can’t be undone."
    }
}
