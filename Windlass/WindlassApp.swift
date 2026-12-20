//
//  WindlassApp.swift
//  Windlass
//
//  Created by Matic Conradi on 5. 6. 2026.
//

import SwiftUI

/// App entry point: any number of browser windows plus the Preferences scene, all sharing the
/// one `AppEnvironment` the app delegate owns (it also needs it to shut down cleanly). Each
/// browser window keeps its own state — the connection it shows, where it is, its inspector and
/// Quick Look — in a `BrowserWindow` (see `ContentView`).
@main
struct WindlassApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView(environment: appDelegate.environment)
        }
        .windowToolbarStyle(.unified)
        .commands {
            SidebarCommands()
            BrowserCommands()
        }

        Settings {
            SettingsView()
                .environment(appDelegate.environment)
        }
    }
}
