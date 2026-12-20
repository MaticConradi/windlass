//
//  AppEnvironment.swift
//  Windlass
//

import Foundation
import Observation

/// Root dependency container, injected into the SwiftUI environment.
///
/// Owns the long-lived, app-scoped state that every window shares: the saved connections,
/// the settings, the pooled S3 sessions, the transfers, and the drag in flight (which can cross
/// windows). What each window shows lives in its own `BrowserWindow`. It is `@Observable` and —
/// under the project's default `MainActor` isolation — main-actor isolated, which suits a
/// UI-facing container. Off-main work lives behind the `actor`-based services it vends (the S3
/// service, which the transfer engine and browsers share).
@Observable
final class AppEnvironment {
    /// A change made in one place that open windows may need to show.
    nonisolated enum Event: Sendable {
        /// An operation finished writing to or removing from these locations, whose cached
        /// listings have already been dropped.
        case listingsChanged([S3Location])
        /// A connection was edited and saved; its open sessions already use the new settings.
        case connectionSaved(Connection)
        /// A connection was removed.
        case connectionRemoved(UUID)
    }

    /// Saved connection profiles (metadata in JSON, secrets in the Keychain).
    let connections: ConnectionStore

    /// User preferences (upload tuning, …), persisted in `UserDefaults`.
    let settings: AppSettings

    /// Off-main owner of the pooled Soto clients. Used for Test Connection,
    /// browsing, transfers, and cross-connection copies.
    let s3 = S3Service()

    /// Download/upload orchestration shown in the transfers popover.
    let transfers: TransferCoordinator

    /// The in-app drag in flight, so drop targets — in any window — can judge it synchronously.
    let dragContext: DragContext

    /// Owns the post-transfer cache-invalidation policy.
    private let refreshCoordinator: TransferRefreshCoordinator

    /// Where changes reach the open windows (see `events()`).
    private let broadcast = Broadcast<Event>()

    /// - Parameters:
    ///   - connections: The saved connections; the app's own unless a test supplies a store of
    ///     throwaway ones.
    ///   - settings: The preferences; the app's own unless a test supplies its own.
    ///   - dragContext: The drag state drop targets share; a test supplies one reading its own
    ///     pasteboard in place of the system's drag pasteboard.
    init(connections: ConnectionStore = ConnectionStore(), settings: AppSettings = AppSettings(),
         dragContext: DragContext = DragContext()) {
        self.connections = connections
        self.settings = settings
        self.dragContext = dragContext
        transfers = TransferCoordinator(s3: s3, store: connections)

        // Post-transfer cache invalidation lives in its own coordinator (see
        // TransferRefreshCoordinator) rather than inline here; it tells the windows afterwards.
        let broadcast = self.broadcast
        refreshCoordinator = TransferRefreshCoordinator(s3: s3, transfers: transfers) { locations in
            broadcast.send(.listingsChanged(locations))
        }

        // Push persisted upload settings into the S3 service, and keep it in sync as the
        // user edits them in Settings. Applied once now for the stored values (`didSet`
        // doesn't fire during init).
        let s3 = self.s3
        settings.onChange = { [weak settings] in
            guard let settings else { return }
            Task {
                await s3.applySettings(uploadConcurrency: settings.uploadConcurrency,
                                       uploadTimeoutSeconds: settings.uploadTimeoutSeconds)
            }
        }
        settings.onChange?()
    }

    /// The changes made from now on that open windows may need to show. A window listens for as
    /// long as it is open (see `BrowserWindow.apply`).
    func events() -> AsyncStream<Event> {
        broadcast.subscribe()
    }

    /// Puts a just-saved connection into effect wherever it's in use. Sessions are pooled by
    /// connection id and windows activate by id, so without this an edit — a corrected secret,
    /// a new endpoint, a rename — wouldn't show until every holder let go of it.
    /// - Parameter connection: The connection as saved.
    func connectionSaved(_ connection: Connection) async {
        // Read back rather than passed in: the Keychain is the source of truth for secrets.
        if let credentials = try? connections.credentialSet(for: connection) {
            await s3.reconfigure(connection, credentials: credentials.single,
                                 memberCredentials: credentials.members)
        }
        broadcast.send(.connectionSaved(connection))
    }

    /// Removes a connection and its saved credentials, and turns every window showing it away
    /// from it — which lets go of its session.
    /// - Parameter connection: The connection to remove.
    func removeConnection(_ connection: Connection) {
        connections.remove(connection)
        broadcast.send(.connectionRemoved(connection.id))
    }
}
