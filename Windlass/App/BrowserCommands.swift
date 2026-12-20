//
//  BrowserCommands.swift
//  Windlass
//

import SwiftUI

/// The browser's menu-bar commands, acting on the focused browser window: New Folder and Upload
/// in the File menu, Refresh and the inspector in View, and navigation in a Go menu.
///
/// Their keyboard shortcuts live here rather than on the toolbar buttons, so they work with the
/// toolbar hidden too, and every one can be found in a menu.
struct BrowserCommands: Commands {
    @FocusedValue(BrowserWindow.self) private var window

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("New Folder") { window?.isCreatingFolder = true }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(window?.canWrite != true)
            Button("Upload…") { window?.isChoosingUploads = true }
                .keyboardShortcut("u", modifiers: .command)
                .disabled(window?.canWrite != true)
        }

        CommandGroup(after: .toolbar) {
            Button("Refresh") { window?.browser.refresh() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(window?.browser.location == nil)
            Button(window?.isInspectorPresented == false ? "Show Inspector" : "Hide Inspector") {
                window?.isInspectorPresented.toggle()
            }
            .keyboardShortcut("i", modifiers: [.command, .option])
            .disabled(window == nil)
            Divider()
        }

        CommandMenu("Go") {
            Button("Back") { window?.browser.goBack() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(window?.browser.canGoBack != true)
            Button("Forward") { window?.browser.goForward() }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(window?.browser.canGoForward != true)
            Button("Enclosing Folder") { window?.browser.goUp() }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(window?.browser.canGoUp != true)
        }
    }
}
