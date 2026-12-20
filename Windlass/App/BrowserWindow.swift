//
//  BrowserWindow.swift
//  Windlass
//

import Foundation
import Observation

/// One browser window's own state: the connection it shows, its browser and Quick Look preview,
/// and whether its inspector and prompts are up.
///
/// Every window has one, so two windows can browse two connections side by side — and items can
/// be dragged between them — while what they work through stays app-wide in `AppEnvironment`:
/// the saved connections, the S3 sessions, and the transfers. Main-actor isolated (the project
/// default).
@Observable
final class BrowserWindow: Identifiable {
    /// Identifies the window to the app-wide layers: a transfer it starts asks its questions here.
    let id = UUID()

    /// Drives the window's object browser.
    let browser: BrowserViewModel

    /// Backs the window's Quick Look panel.
    let preview: PreviewController

    /// The connection the window is pointed at, if any.
    var activeConnectionID: UUID?

    /// Whether the trailing inspector panel is shown.
    var isInspectorPresented = true

    /// Whether the New Folder prompt is up — raised from the toolbar or the File menu.
    var isCreatingFolder = false

    /// Whether the upload panel is up — raised from the toolbar or the File menu.
    var isChoosingUploads = false

    private let store: ConnectionStore

    /// Creates a window's state. Cheap, and starts nothing: whatever the window does, it does
    /// once it's on screen.
    /// - Parameters:
    ///   - s3: The shared S3 service, which the browser and Quick Look work through.
    ///   - store: The saved connections `activeConnectionID` names one of.
    init(s3: S3Service, store: ConnectionStore) {
        self.store = store
        browser = BrowserViewModel(s3: s3, store: store)
        preview = PreviewController(s3: s3)
    }

    /// The connection the window is pointed at, as currently saved.
    var activeConnection: Connection? {
        activeConnectionID.flatMap(store.connection(withID:))
    }

    /// Whether files can be uploaded, or a folder made, where the window is: inside a bucket.
    var canWrite: Bool { browser.location?.bucket != nil }

    /// Brings the window up to date with a change made somewhere else in the app.
    /// - Parameter event: What changed.
    func apply(_ event: AppEnvironment.Event) async {
        switch event {
        case .listingsChanged(let locations):
            if let current = browser.location, locations.contains(where: { $0.contains(current) }) {
                browser.refresh()
            }
        case .connectionSaved(let connection):
            if activeConnectionID == connection.id {
                await browser.connectionChanged(connection)
            }
        case .connectionRemoved(let id):
            // Clearing the selection lets the browser go, along with its session.
            if activeConnectionID == id { activeConnectionID = nil }
        }
    }

    /// Lets go of what the window holds — its browsing session, any preview still downloading —
    /// once it has closed.
    func close() async {
        preview.cancelLoading()
        await browser.activate(connection: nil)
    }
}
