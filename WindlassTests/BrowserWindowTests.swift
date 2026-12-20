//
//  BrowserWindowTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

/// How a window takes in a change made elsewhere. Needs no server: a listing fails fast when no
/// session is open, which is enough to see whether a refresh started.
struct BrowserWindowTests {
    private func makeWindow() -> BrowserWindow {
        // Never written: only loading or saving a connection touches the file.
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("BrowserWindowTests-\(UUID().uuidString)/connections.json")
        return BrowserWindow(s3: S3Service(), store: ConnectionStore(fileURL: file))
    }

    /// A window that has finished (failing to) list `location`.
    private func makeWindow(showing location: S3Location) async -> BrowserWindow {
        let window = makeWindow()
        window.browser.navigate(to: location)
        _ = await waitUntil { window.browser.loadState != .loading }
        return window
    }

    @Test func aRemovedConnectionLeavesOnlyTheWindowsShowingIt() async {
        let removed = UUID(), kept = UUID()
        let showingRemoved = makeWindow(), showingKept = makeWindow()
        showingRemoved.activeConnectionID = removed
        showingKept.activeConnectionID = kept

        await showingRemoved.apply(.connectionRemoved(removed))
        await showingKept.apply(.connectionRemoved(removed))

        #expect(showingRemoved.activeConnectionID == nil)
        #expect(showingKept.activeConnectionID == kept)
    }

    @Test func aChangeWhereTheWindowIsRefreshesIt() async {
        let folder = S3Location(connectionID: UUID(), bucket: "photos", prefix: "trips/")
        let window = await makeWindow(showing: folder)

        // An upload into the bucket's root covers the folder beneath it.
        await window.apply(.listingsChanged([S3Location(connectionID: folder.connectionID, bucket: "photos")]))

        #expect(window.browser.loadState == .loading)
    }

    @Test func aChangeElsewhereLeavesTheWindowAlone() async {
        let folder = S3Location(connectionID: UUID(), bucket: "photos", prefix: "trips/")
        let window = await makeWindow(showing: folder)
        let before = window.browser.loadState

        await window.apply(.listingsChanged([S3Location(connectionID: folder.connectionID, bucket: "archive")]))

        #expect(window.browser.loadState == before)
    }

    @Test func eachWindowHasItsOwnIdentity() {
        #expect(makeWindow().id != makeWindow().id)
    }
}
