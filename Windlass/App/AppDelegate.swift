//
//  AppDelegate.swift
//  Windlass
//

import AppKit

/// Owns the app's single `AppEnvironment`, which every scene is handed, and ensures every open
/// Soto `AWSClient` is shut down before the process exits. Soto asserts in `deinit` if a client
/// is released without `shutdown()`, so on normal quit termination waits for the async shutdown.
final class AppDelegate: NSObject, NSApplicationDelegate {
    let environment = AppEnvironment()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Clean up drag-out scratch files left over from previous sessions (Finder
        // reads them after the drag completes, so they can't be deleted inline).
        TempScratch.reapOldDirectories()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let running = environment.transfers.activeCount
        if running > 0, !Self.confirmQuit(cancelling: running) {
            return .terminateCancel
        }
        Task {
            // Drain in-flight transfers first so their requests (and multipart aborts)
            // complete against a live client, then close every open session.
            await environment.transfers.cancelAll()
            await environment.s3.shutdownAll()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Asks whether to quit although operations are still under way, which quitting cancels.
    /// Cancel is the default, so a ⌘Q that wasn't meant doesn't throw away an upload.
    /// - Parameter running: How many operations are under way.
    /// - Returns: Whether to quit.
    private static func confirmQuit(cancelling running: Int) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Quit with \(Formatters.count(running, "operation")) in progress?"
        alert.informativeText = "Quitting cancels \(running == 1 ? "it" : "them"). Unfinished uploads are discarded, and unfinished downloads removed."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}
