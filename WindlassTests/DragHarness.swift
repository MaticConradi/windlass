//
//  DragHarness.swift
//  WindlassTests
//

import AppKit
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Windlass

/// Plays AppKit's part in a drag, against the app's real views.
///
/// A real drag is a modal mouse-tracking session, which a test can't drive without taking over
/// the mouse. But everything the app does happens at its two edges, and those can be called
/// directly:
///
/// - **Drag start**: AppKit asks the table's data source for a pasteboard writer per dragged row
///   (`outlineView(_:pasteboardWriterForItem:)`). SwiftUI answers by calling the row's
///   `itemProvider` — the app's own drag code — and wrapping it in a file promise.
/// - **Drop**: AppKit sends `draggingEntered`/`draggingUpdated`/`performDragOperation` to the
///   view registered for the dragged types under the cursor. SwiftUI registers one such view per
///   `.onDrop`, framed to its target, and turns the calls into the app's `DropDelegate` calls.
///
/// What a test can't reach is only AppKit's own tracking between the two, and Finder's side of a
/// promise — for which `fulfilPromise` makes the same two delegate calls AppKit makes when Finder
/// accepts one.
@MainActor
final class DragHarness {
    let fixture: S3Fixture
    /// The window's own state, as `ContentView` would hold it.
    let browserWindow: BrowserWindow
    let window: NSWindow
    private let hosting: NSView
    /// Brings the window up to date with changes made elsewhere, as `ContentView` does.
    private var events: Task<Void, Never>?

    var browser: BrowserViewModel { browserWindow.browser }

    init(_ fixture: S3Fixture) {
        self.fixture = fixture
        let browserWindow = BrowserWindow(s3: fixture.s3, store: fixture.store)
        self.browserWindow = browserWindow
        fixture.transfers.windowOpened(browserWindow.id)
        let root = HStack(spacing: 0) {
            SidebarView().frame(width: 240)
            BrowserView(model: browserWindow.browser)
        }
        .environment(fixture.environment)
        .environment(browserWindow)
        .frame(width: 1000, height: 700)
        let hosting = NSHostingView(rootView: root)
        self.hosting = hosting
        // Far off every screen: shown, so the table lays out its rows, but never visible.
        window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1000, height: 700),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFrontRegardless()
        let stream = fixture.environment.events()
        events = Task { [browserWindow] in
            for await event in stream { await browserWindow.apply(event) }
        }
    }

    /// Points the window at `location` and waits for its listing and layout.
    func show(_ location: S3Location, on connection: Connection) async throws {
        if browserWindow.activeConnectionID != connection.id {
            browserWindow.activeConnectionID = connection.id
            await browser.activate(connection: connection)
        }
        browser.navigate(to: location)
        try await waitForListing(at: location)
    }

    func waitForListing(at location: S3Location) async throws {
        let loaded = await waitUntil(timeout: .seconds(10)) {
            self.browser.location == location && self.browser.loadState == .loaded
        }
        try #require(loaded, "the browser didn't finish listing \(location.bucket ?? "/")/\(location.prefix)")
        await layOut()
    }

    /// Lets SwiftUI and the table catch up with the model.
    func layOut() async {
        for _ in 0..<3 {
            hosting.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try? await Task.sleep(for: .milliseconds(60))
        }
    }

    func close() async {
        events?.cancel()
        window.orderOut(nil)
        window.close()
        fixture.transfers.windowClosed(browserWindow.id)
        await browserWindow.close()
    }

    // MARK: Views

    /// The object table: the outline view with the browser's four columns.
    var table: NSOutlineView {
        get throws {
            try #require(Self.views(NSOutlineView.self, in: hosting).first { $0.tableColumns.count == 4 },
                         "no object table")
        }
    }

    /// The sidebar's connection list: the one-column outline view.
    var sidebar: NSOutlineView {
        get throws {
            try #require(Self.views(NSOutlineView.self, in: hosting).first { $0.tableColumns.count == 1 },
                         "no sidebar list")
        }
    }

    private static func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }

    private static func allViews(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { allViews(in: $0) }
    }

    /// Every view registered as a drop destination — one per `.onDrop` — with its frame in
    /// window coordinates.
    private var destinations: [(view: NSView, frame: NSRect, depth: Int)] {
        Self.allViews(in: hosting).compactMap { view in
            guard !view.registeredDraggedTypes.isEmpty, !view.isHiddenOrHasHiddenAncestor else { return nil }
            var depth = 0
            var ancestor = view.superview
            while let next = ancestor { depth += 1; ancestor = next.superview }
            return (view, view.convert(view.bounds, to: nil), depth)
        }
    }

    // MARK: Points to drop on

    /// The middle of a row's name, where a drop onto a folder or bucket row lands.
    func point(onRow name: String) throws -> NSPoint {
        let index = try #require(browser.displayItems.firstIndex { $0.name == name }, "no row named \(name)")
        let table = try table
        let cell = table.convert(table.frameOfCell(atColumn: 0, row: index), to: nil)
        return NSPoint(x: cell.minX + 40, y: cell.midY)
    }

    /// Empty table space below the rows: the current folder's own drop target.
    func pointBelowRows() throws -> NSPoint {
        let table = try table
        let visible = table.convert(table.visibleRect, to: nil)
        let lastRow = table.numberOfRows - 1
        let below = lastRow >= 0 ? table.convert(table.rect(ofRow: lastRow), to: nil).minY - 30 : visible.midY
        try #require(below > visible.minY, "no empty space below the rows")
        return NSPoint(x: visible.midX, y: below)
    }

    /// The breadcrumbs that take drops, left to right: the bucket, then each folder.
    func crumbPoints() throws -> [NSPoint] {
        let tableFrame = try table.enclosingScrollView.map { $0.convert($0.bounds, to: nil) } ?? .zero
        return destinations
            .filter { $0.frame.minY >= tableFrame.maxY && $0.frame.minX >= 240 && $0.frame.height < 44 }
            .sorted { $0.frame.minX < $1.frame.minX }
            .map { NSPoint(x: $0.frame.midX, y: $0.frame.midY) }
    }

    /// The sidebar row of `connection`. The list's rows that hold a drop target are the
    /// connections, in order; its first row is the "Connections" section header, which holds none.
    func point(onConnection connection: Connection) throws -> NSPoint {
        let index = try #require(fixture.store.connections.firstIndex { $0.id == connection.id })
        let sidebar = try sidebar
        let targets = destinations.map { NSPoint(x: $0.frame.midX, y: $0.frame.midY) }
        let rows = (0..<sidebar.numberOfRows)
            .map { sidebar.convert(sidebar.rect(ofRow: $0), to: nil) }
            .filter { row in targets.contains { row.contains($0) } }
        try #require(rows.count == fixture.store.connections.count,
                     "expected a droppable row per connection, found \(rows.count)")
        return NSPoint(x: rows[index].midX, y: rows[index].midY)
    }

    // MARK: Dragging out

    /// Starts a drag of the rows named `names` the way AppKit does: selects them, then asks the
    /// table for a writer per dragged row. Returns the writers, whose first is the row grabbed.
    func writers(dragging names: [String]) throws -> [NSPasteboardWriting] {
        let items = try names.map { name in
            try #require(browser.displayItems.first { $0.name == name }, "no row named \(name)")
        }
        if items.count > 1 { browser.selection = Set(items.map(\.id)) }
        let table = try table
        return try items.map { item in
            let row = try #require(browser.displayItems.firstIndex(of: item))
            let node = try #require(table.item(atRow: row))
            return try #require(table.dataSource?.outlineView?(table, pasteboardWriterForItem: node),
                                "the row \(item.name) can't be dragged")
        }
    }

    /// Puts a drag of `names` from this window on the drag pasteboard.
    func beginDrag(_ names: [String]) throws {
        let pasteboard = fixture.dragPasteboard
        pasteboard.clearContents()
        pasteboard.writeObjects(try writers(dragging: names))
    }

    /// Puts a Finder drag of `urls` on the drag pasteboard.
    func beginFinderDrag(_ urls: [URL]) {
        Self.write(urls, to: fixture.dragPasteboard)
    }

    /// A drag of `urls` on a pasteboard of its own, as a drag out of a Dock stack brings.
    static func dockDrag(_ urls: [URL]) -> NSPasteboard {
        let pasteboard = NSPasteboard(name: .init("WindlassTests-dock-\(UUID().uuidString)"))
        write(urls, to: pasteboard)
        return pasteboard
    }

    private static func write(_ urls: [URL], to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        pasteboard.writeObjects(urls.map { $0 as NSURL })
    }

    /// Does what AppKit does when Finder accepts a dragged row's file promise into `directory`:
    /// asks the promise for its file name, then to write the file there.
    /// - Returns: The file or folder written.
    static func fulfilPromise(_ writer: NSPasteboardWriting, into directory: URL) async throws -> URL {
        let promise = try #require(writer as? NSFilePromiseProvider, "the row's drag carries no file promise")
        let delegate = try #require(promise.delegate)
        let name = delegate.filePromiseProvider(promise, fileNameForType: promise.fileType)
        let destination = directory.appendingPathComponent(name)
        let outcome = OutcomeBox()
        delegate.filePromiseProvider(promise, writePromiseTo: destination) { error in outcome.set(error) }
        try #require(await waitUntil(timeout: .seconds(20)) { outcome.isSet }, "the promise was never fulfilled")
        if let error = outcome.error { throw error }
        return destination
    }

    // MARK: Dropping

    /// How a target answered a drag: the operation it proposed while hovered (`[]` when it refused
    /// it), and whether it took the drop.
    struct Outcome {
        let proposal: NSDragOperation
        let accepted: Bool
    }

    /// Drags what's on the drag pasteboard over `point` and drops it there, as AppKit would.
    /// - Parameters:
    ///   - source: The dragging source — the table for an in-app drag, `nil` from Finder.
    ///   - pasteboard: The drag's own pasteboard. An AppKit drag (this app's, Finder's) uses the
    ///     system drag pasteboard, the default; a drag from a Dock stack brings one of its own,
    ///     leaving the system one holding whatever the last drag put there.
    @discardableResult
    func drop(at point: NSPoint, from source: Any? = nil, pasteboard: NSPasteboard? = nil) throws -> Outcome {
        let target = try destination(at: point)
        let info = FakeDraggingInfo(window: window, location: point,
                                    pasteboard: pasteboard ?? fixture.dragPasteboard, source: source)
        _ = target.draggingEntered(info)
        let proposal = target.draggingUpdated(info)
        guard !proposal.isEmpty else {
            target.draggingExited(info)
            return Outcome(proposal: proposal, accepted: false)
        }
        let accepted = target.prepareForDragOperation(info) && target.performDragOperation(info)
        target.concludeDragOperation(info)
        return Outcome(proposal: proposal, accepted: accepted)
    }

    /// Holds the drag over `point` until `opened` holds — the target having spring-loaded — or
    /// `timeout` passes, then leaves without dropping.
    ///
    /// Waits on the outcome rather than for a fixed time: the dwell is a timer on the main actor,
    /// which a busy parallel run can hold up past any fixed hover.
    /// - Returns: The operation the target proposed, and whether `opened` came to hold.
    func hover(at point: NSPoint, from source: Any? = nil, timeout: Duration = .seconds(10),
               until opened: () -> Bool) async throws -> (proposal: NSDragOperation, opened: Bool) {
        let target = try destination(at: point)
        let info = FakeDraggingInfo(window: window, location: point, pasteboard: fixture.dragPasteboard, source: source)
        _ = target.draggingEntered(info)
        let proposal = target.draggingUpdated(info)
        let didOpen = await waitUntil(timeout: timeout, opened)
        target.draggingExited(info)
        return (proposal, didOpen)
    }

    /// The drop target AppKit would pick at `point`: the deepest registered view under it.
    private func destination(at point: NSPoint) throws -> NSView {
        let candidates = destinations.filter { $0.frame.contains(point) }
        return try #require(candidates.max { $0.depth < $1.depth }?.view, "nothing takes drops at \(point)")
    }
}

/// The `NSDraggingInfo` AppKit hands a drop target, for a drag that isn't really in flight.
final class FakeDraggingInfo: NSObject, NSDraggingInfo {
    private let window: NSWindow
    private let location: NSPoint
    private let pasteboard: NSPasteboard
    private let source: Any?

    init(window: NSWindow, location: NSPoint, pasteboard: NSPasteboard, source: Any?) {
        self.window = window
        self.location = location
        self.pasteboard = pasteboard
        self.source = source
    }

    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { .every }
    var draggingLocation: NSPoint { location }
    var draggedImageLocation: NSPoint { location }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { pasteboard }
    var draggingSource: Any? { source }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}

    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
                                classes classArray: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
        var stop: ObjCBool = false
        for (index, object) in (pasteboard.readObjects(forClasses: classArray, options: searchOptions) ?? []).enumerated() {
            guard let writer = object as? NSPasteboardWriting else { continue }
            block(NSDraggingItem(pasteboardWriter: writer), index, &stop)
            if stop.boolValue { return }
        }
    }
}

/// Where a promise's completion, called on some other thread, leaves its result.
nonisolated final class OutcomeBox: Sendable {
    private let state = Mutex<(set: Bool, error: (any Error)?)>((false, nil))
    func set(_ error: (any Error)?) { state.withLock { $0 = (true, error) } }
    var isSet: Bool { state.withLock { $0.set } }
    var error: (any Error)? { state.withLock { $0.error } }
}

import Synchronization
