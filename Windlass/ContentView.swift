//
//  ContentView.swift
//  Windlass
//
//  Created by Matic Conradi on 5. 6. 2026.
//

import QuickLook
import SwiftUI

/// One browser window: a connections sidebar leading the object browser, with a trailing
/// inspector panel for the current selection.
///
/// Owns the window's `BrowserWindow` and hands it — with the app-wide `AppEnvironment` — to
/// everything inside, and to the menu bar's commands while the window is focused.
struct ContentView: View {
    private let environment: AppEnvironment
    @State private var window: BrowserWindow

    /// - Parameter environment: The app-wide state the window works through.
    init(environment: AppEnvironment) {
        self.environment = environment
        // SwiftUI keeps the first value a view's `@State` is given, so a later re-evaluation of
        // the scene builds a state that is simply dropped; its initializer is cheap and starts
        // nothing (see `.task` below for what the window does once it's open).
        _window = State(initialValue: BrowserWindow(s3: environment.s3, store: environment.connections))
    }

    var body: some View {
        @Bindable var preview = window.preview

        NavigationSplitView {
            SidebarView()
        } detail: {
            detail
        }
        .inspector(isPresented: $window.isInspectorPresented) {
            InspectorView(model: window.browser)
                .inspectorColumnWidth(min: 250, ideal: 290, max: 420)
        }
        .task(id: window.activeConnectionID) {
            await window.browser.activate(connection: window.activeConnection)
        }
        .task {
            // The window's life: while it's open, its transfers can ask it questions and it hears
            // about changes made elsewhere — operations finishing, connections edited or removed.
            // Once it closes, it lets go of what it holds.
            environment.transfers.windowOpened(window.id)
            for await event in environment.events() {
                await window.apply(event)
            }
            environment.transfers.windowClosed(window.id)
            await window.close()
        }
        // A preview still downloading for where the window was is no longer wanted there.
        .onChange(of: window.browser.location) { window.preview.cancelLoading() }
        .quickLookPreview($preview.url)
        .overlay {
            if let loading = preview.loading {
                PreviewLoadingOverlay(loading: loading) { preview.cancelLoading() }
            }
        }
        .alert("Preview Unavailable", isPresented: .isPresent($preview.failure), presenting: preview.failure) { _ in
            Button("OK", role: .cancel) {}
        } message: { failure in
            Text(failure)
        }
        .focusedSceneValue(window)
        .environment(window)
        .environment(environment)
    }

    @ViewBuilder
    private var detail: some View {
        if window.activeConnectionID != nil {
            BrowserView(model: window.browser)
        } else {
            ContentUnavailableView(
                "No Connection Selected",
                systemImage: "tray",
                description: Text("Select a connection in the sidebar to browse its buckets.")
            )
        }
    }
}

#Preview {
    ContentView(environment: AppEnvironment())
}
