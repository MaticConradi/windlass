//
//  BrowserViewModel.swift
//  Windlass
//

import Foundation
import Observation

/// Drives the object browser for the active connection: activation, listing,
/// navigation, sorting, and selection. Main-actor isolated (the project default).
@Observable
final class BrowserViewModel {
    enum LoadState: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    private(set) var location: S3Location?
    private(set) var items: [S3Item] = [] {
        didSet { rebuildSorted() }
    }
    private(set) var loadState: LoadState = .idle

    /// Non-fatal banner for the current listing (e.g. restricted bucket listing).
    private(set) var notice: String?

    /// A user-facing message for a failed direct write (new folder), or `nil` when there is
    /// none. Move, rename, copy, and delete run through the transfer coordinator and carry
    /// their own errors, so they never set this.
    var operationError: String?

    var selection: Set<S3Item.ID> = [] {
        didSet { rebuildSelectedItems() }
    }
    var sortOrder: [KeyPathComparator<S3Item>] = [KeyPathComparator(\.name)] {
        didSet { rebuildSorted() }
    }

    /// Client-side filter applied to the current listing.
    var searchText = "" {
        didSet { applyFilter() }
    }

    /// `items` sorted for display (folders/buckets pinned above objects, then by
    /// the active column order). Recomputed only when `items` or `sortOrder`
    /// change — not on every view-body evaluation — so large listings stay
    /// responsive to clicks.
    private(set) var displayItems: [S3Item] = []

    /// `items` sorted but unfiltered — kept so a search keystroke only re-filters this
    /// (cheap) rather than re-sorting the whole listing each character.
    private var sortedItems: [S3Item] = []

    /// The selected rows the table is showing, in display order — what a drag, a delete, or the
    /// inspector acts on. A row the filter hides stays in `selection`, so clearing the filter
    /// shows it selected again, but nothing is done to it unseen.
    ///
    /// Cached, recomputed only when `selection` or `displayItems` change instead of O(n) on
    /// every view-body read.
    private(set) var selectedItems: [S3Item] = []

    private(set) var connectionName: String = ""

    private let s3: S3Service
    private let store: ConnectionStore
    private var loadTask: Task<Void, Never>?

    /// The pool reference for the connection currently being browsed. Held so the session
    /// stays open while viewed and released when switching away — but the client itself only
    /// shuts down once no transfer is using it either.
    private let browseSession: RetainedSession

    /// In-app navigation history (visited locations) and the current position,
    /// powering Back/Forward like a browser.
    private var history: [S3Location] = []
    private var historyIndex = -1

    init(s3: S3Service, store: ConnectionStore) {
        self.s3 = s3
        self.store = store
        self.browseSession = RetainedSession(s3: s3)
    }

    var canGoUp: Bool { location?.parent != nil }
    var canGoBack: Bool { historyIndex > 0 }
    var canGoForward: Bool { historyIndex >= 0 && historyIndex < history.count - 1 }

    /// Sorts `items` once (folder pinning + active column order). Called only when the
    /// listing or the sort order changes.
    private func rebuildSorted() {
        sortedItems = items.sorted { lhs, rhs in
            if lhs.isContainer != rhs.isContainer { return lhs.isContainer }
            for comparator in sortOrder {
                let result = comparator.compare(lhs, rhs)
                if result != .orderedSame { return result == .orderedAscending }
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        applyFilter()
    }

    /// Filters the already-sorted list by `searchText`, preserving order. Called on each
    /// search keystroke — no re-sort.
    private func applyFilter() {
        displayItems = searchText.isEmpty
            ? sortedItems
            : sortedItems.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
        rebuildSelectedItems()
    }

    private func rebuildSelectedItems() {
        selectedItems = displayItems.filter { selection.contains($0.id) }
    }

    // MARK: Activation

    /// Switches to a connection (or clears, when nil): activates the Soto client
    /// and loads the starting location.
    func activate(connection: Connection?) async {
        loadTask?.cancel()
        selection = []

        guard let connection else {
            connectionName = ""
            location = nil
            items = []
            loadState = .idle
            notice = nil
            operationError = nil
            history = []
            historyIndex = -1
            await browseSession.release()
            return
        }

        connectionName = connection.name
        loadState = .loading
        items = []

        do {
            // Missing credentials surface from the swap itself, as the session's build error.
            let credentials = try store.credentialSet(for: connection)
            try await browseSession.swap(to: connection, credentials: credentials.single,
                                         memberCredentials: credentials.members)
            if Task.isCancelled { return }
            goHome(connection)
        } catch is CancellationError {
            // Overtaken by a newer activation, which owns the browser's state.
        } catch {
            loadState = .failed(S3Error.message(for: error))
        }
    }

    /// The location to land on when a connection is selected. Aggregate
    /// connections always open to the union of buckets (no per-region default).
    private func startLocation(for connection: Connection) -> S3Location {
        guard !connection.isAggregate else {
            return S3Location(connectionID: connection.id)
        }
        let bucket = connection.defaultBucket?.trimmed
        return S3Location(connectionID: connection.id, bucket: (bucket?.isEmpty == false) ? bucket : nil)
    }

    // MARK: Navigation

    /// Navigates into a bucket or folder row. Objects open via Quick Look / download
    /// instead, so they're ignored here.
    func open(_ item: S3Item) {
        guard let destination = location?.contents(of: item) else { return }
        navigate(to: destination)
    }

    /// User navigation to a new location: records history (truncating any
    /// forward entries), then loads (cache-first).
    /// - Parameters:
    ///   - newLocation: Where to go.
    ///   - child: A location directly beneath `newLocation` whose row to select once the
    ///     listing arrives, or `nil` to select nothing.
    func navigate(to newLocation: S3Location, revealing child: S3Location? = nil) {
        if historyIndex < history.count - 1 {
            history.removeSubrange((historyIndex + 1)...)
        }
        history.append(newLocation)
        historyIndex = history.count - 1
        beginLoad(newLocation, revealing: child)
    }

    func goBack() {
        guard canGoBack else { return }
        historyIndex -= 1
        beginLoad(history[historyIndex])
    }

    func goForward() {
        guard canGoForward else { return }
        historyIndex += 1
        beginLoad(history[historyIndex])
    }

    /// Goes to the enclosing folder — the bucket list, from a bucket's root — with the folder or
    /// bucket just left selected, as Finder does, so Return goes straight back down.
    func goUp() {
        guard let location, let parent = location.parent else { return }
        navigate(to: parent, revealing: location)
    }

    /// Puts a just-saved edit of the browsed connection into effect without leaving the current
    /// location: `S3Service.reconfigure` has already rebuilt the open session's clients, so a
    /// refetch picks up the new settings — and a rename only needs the new name.
    ///
    /// Starts over from the connection's landing location instead when the current one no
    /// longer fits it (say, the aggregate member it's in was removed), or when no session is held
    /// for it — the last activation failed, perhaps for want of credentials.
    /// - Parameter connection: The connection as saved.
    func connectionChanged(_ connection: Connection) async {
        guard let location, location.connectionID == connection.id,
              browseSession.connectionID == connection.id, Self.location(location, fits: connection)
        else {
            await activate(connection: connection)
            return
        }
        connectionName = connection.name
        refresh()
    }

    /// Whether `location` still names a place in `connection` as edited: a location inside an
    /// aggregate's member needs that member to still be there.
    private static func location(_ location: S3Location, fits connection: Connection) -> Bool {
        guard let memberID = location.memberID else {
            // An aggregate routes a bucket by its member, which this location doesn't name.
            return location.isBucketsRoot || !connection.isAggregate
        }
        return connection.members?.contains { $0.id == memberID } == true
    }

    /// Returns to the connection's default landing location, starting a fresh history there.
    /// Used on activation and when re-selecting the already-active connection in the sidebar.
    func goHome(_ connection: Connection) {
        let start = startLocation(for: connection)
        history = [start]
        historyIndex = 0
        beginLoad(start)
    }

    // MARK: Drag and drop

    /// The drag payload for `item`. Dragging a row that's part of the selection drags the whole
    /// selection, so a multi-row drag doesn't silently collapse to one item.
    /// - Parameter item: The row being dragged.
    /// - Returns: The payload to carry, or `nil` when there's no active location or nothing to drag.
    func dragPayload(for item: S3Item) -> S3ItemDragPayload? {
        guard let location else { return nil }
        var items = selection.contains(item.id) ? selectedItems : [item]

        // Inside a bucket the location owns the member. At the buckets root it doesn't —
        // each row is tagged with the aggregate member it was listed from — so take it from
        // the dragged row, and drop co-selected rows from other members, since the payload
        // carries a single member for the whole drag.
        let memberID = location.memberID ?? item.memberID
        if location.memberID == nil, memberID != nil {
            items = items.filter { $0.memberID == memberID }
        }
        guard !items.isEmpty else { return nil }

        return S3ItemDragPayload(
            connectionID: location.connectionID,
            // The location is authoritative for the bucket: at the buckets root there isn't
            // one, and the rows there carry their bucket in `name` instead.
            bucket: location.bucket ?? "",
            memberID: memberID,
            sourcePrefix: location.prefix,
            items: items
        )
    }

    /// The location a folder or bucket row's contents live at — where a drop onto that row
    /// lands. Other rows can't receive items.
    /// - Parameter item: The row being targeted.
    /// - Returns: The destination location, or `nil` when the row can't receive drops (a plain
    ///   object, or there's no active location).
    func dropDestination(for item: S3Item) -> S3Location? {
        location?.contents(of: item)
    }

    // MARK: Writes

    func createFolder(named name: String) {
        performWrite { bucket, location in
            try await self.s3.createFolder(connectionID: location.connectionID, bucket: bucket, parentPrefix: location.prefix, name: name, memberID: location.memberID)
        }
    }

    /// Runs a direct write against the current location — one that changes only that location's
    /// own listing — then drops its cached listing and refreshes it, or reports the failure.
    private func performWrite(_ operation: @escaping (_ bucket: String, _ location: S3Location) async throws -> Void) {
        guard let location, let bucket = location.bucket else { return }
        let target = location
        Task {
            do {
                try await operation(bucket, target)
                await s3.invalidate(target)
                // Only reflect the write if the browser hasn't since navigated elsewhere, so a
                // late-completing write can't refresh (or report an error against) a location the
                // user has already left.
                if self.location == target { refresh() }
            } catch {
                if self.location == target { operationError = S3Error.message(for: error) }
            }
        }
    }

    /// Re-fetches the current location, bypassing the cache. The rows already shown stay — still
    /// selected, and scrolled where they were — until the new listing replaces them, rather than
    /// giving way to a spinner the way a newly visited location does. (Every finished transfer
    /// into the folder on screen refreshes it.)
    func refresh() {
        guard let location else { return }
        beginLoad(location, forceRefresh: true)
    }

    /// Moves to `newLocation` straight away and starts listing it. The location changes before
    /// any `await`, so a second navigation issued before the listing arrives — ⌘↑ held down —
    /// starts from where the first one went rather than from where it began.
    ///
    /// Listing the location already on screen again keeps its rows and selection meanwhile.
    private func beginLoad(_ newLocation: S3Location, forceRefresh: Bool = false, revealing child: S3Location? = nil) {
        loadTask?.cancel()
        let isReload = newLocation == location && loadState == .loaded
        if location != newLocation { searchText = "" }
        location = newLocation
        if !isReload {
            selection = []
            notice = nil
            loadState = .loading
        }
        loadTask = Task { await load(newLocation, forceRefresh: forceRefresh, revealing: child) }
    }

    // MARK: Loading

    private func load(_ newLocation: S3Location, forceRefresh: Bool, revealing child: S3Location?) async {
        do {
            let result = try await s3.list(newLocation, forceRefresh: forceRefresh)
            if Task.isCancelled { return }
            items = result.items
            if let child {
                selection = Set(items.lazy.filter { newLocation.contents(of: $0) == child }.map(\.id))
            } else {
                // A reload keeps what was selected, less whatever has gone.
                let remaining = selection.intersection(items.lazy.map(\.id))
                if remaining != selection { selection = remaining }
            }
            notice = result.notice
            loadState = .loaded
        } catch is CancellationError {
            // Superseded by a newer navigation; leave state to the newer load.
        } catch {
            if Task.isCancelled { return }
            items = []
            loadState = .failed(S3Error.message(for: error))
        }
    }
}
