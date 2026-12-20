//
//  S3Service.swift
//  Windlass
//

import Foundation
import NIOCore
import SotoS3

/// Off-main owner of the open connections' Soto clients, kept in a reference-
/// counted pool (see `retain`/`release`) so each connection stays alive as long
/// as the browser or a transfer is using it. An `actor`, so all S3 work is
/// serialized and runs off the main actor; results are `Sendable` and cross back
/// to the UI cleanly.
actor S3Service {
    /// Open connections, keyed by connection id, kept alive by reference counting:
    /// a session lives as long as the browser or any in-flight transfer holds a
    /// reference (see `retain`/`release`). This lets many providers stay open at
    /// once and means switching the browsed connection never tears a client out
    /// from under a running transfer.
    private var sessions: [UUID: Session] = [:]

    /// One region/endpoint of a connection. A normal connection has a single
    /// member; an aggregate one has several, each with its own client.
    private struct Member: Sendable {
        let id: UUID
        let label: String
        /// The single-endpoint connection backing this member (the connection
        /// itself for non-aggregate). Used by the per-bucket region probe.
        let connection: Connection
        /// The member's clients. `clients.s3` is built with the member's configured (or
        /// default) region, used for ListBuckets and as the base for object operations.
        let clients: S3ServiceFactory.Built
    }

    /// A live connection and its clients. A reference type so the refcount and the
    /// per-connection caches are shared in place; this is also what makes the
    /// evict-before-shutdown ordering in `release` safe (see there).
    private final class Session {
        /// The parent connection (provider, `isAggregate`, `defaultBucket`, …).
        private(set) var connection: Connection
        private(set) var members: [Member]
        private(set) var membersByID: [UUID: Member]
        /// Clients a `reconfigure` replaced. Requests already in flight may still be using
        /// them, so they are shut down with the session rather than straight away.
        private(set) var retiredMembers: [Member] = []
        var refcount = 0

        /// For multi-region providers: cache of S3 services per resolved region
        /// (all sharing one client) and the discovered region per bucket. A single
        /// account can hold buckets across many regions, each on its own endpoint,
        /// so object operations route per bucket.
        var regionClients: [String: S3] = [:]
        var bucketRegions: [String: String] = [:]
        /// In-flight region probes, keyed by bucket, so concurrent object operations on
        /// the same not-yet-resolved bucket await one probe instead of each spinning up
        /// its own `URLSession` and rebuilding a regional client.
        var bucketRegionProbes: [String: Task<String?, Never>] = [:]
        /// Aggregate connections: bucket name → owning member id, populated by the
        /// fan-out ListBuckets. A fallback for routing when a caller has a bucket
        /// name but no member id (the location/item normally carries it).
        var bucketOwner: [String: UUID] = [:]
        /// Cached folder listings, keyed by location, so revisits and Back/Forward
        /// don't re-hit the API. Invalidated on writes and bounded (LRU) so a long
        /// session browsing a large account doesn't retain every visited prefix.
        let listings = ListingCache()

        init(connection: Connection, members: [Member]) {
            self.connection = connection
            self.members = members
            self.membersByID = Dictionary(uniqueKeysWithValues: members.map { ($0.id, $0) })
        }

        /// Every client the session has built, current and retired — what closing it shuts down.
        var allMembers: [Member] { members + retiredMembers }

        /// Points the session at an edited connection: new requests use `members`, the
        /// previous clients are retired, and everything learned through them is forgotten.
        func reconfigure(_ connection: Connection, members: [Member]) {
            retiredMembers += self.members
            self.connection = connection
            self.members = members
            membersByID = Dictionary(uniqueKeysWithValues: members.map { ($0.id, $0) })
            regionClients = [:]
            bucketRegions = [:]
            bucketRegionProbes = [:]
            bucketOwner = [:]
            listings.invalidateAll()
        }
    }

    /// The default number of concurrent upload requests, used until `applySettings`
    /// applies the user's stored preference. The single source of truth for that
    /// default — `AppSettings` reads it for its own fallback so the two can't drift.
    nonisolated static let defaultUploadConcurrency = 4

    /// The default per-request upload timeout, in seconds; the single source of truth shared
    /// with `AppSettings`, like `defaultUploadConcurrency`.
    nonisolated static let defaultUploadTimeoutSeconds = 120

    /// Caps in-flight upload requests across all transfers. Bulk upload is
    /// bandwidth-bound, not latency-bound: too many concurrent multi-megabyte
    /// parts split a single uplink so thin that each one slows below the request
    /// deadline and they all time out together (congestion collapse), so this is
    /// kept low. A little concurrency still helps overlap per-request latency and
    /// many-small-files; saturating the pipe doesn't need much more.
    private let uploadSemaphore = AsyncSemaphore(S3Service.defaultUploadConcurrency)

    /// Max parts of a single large file uploaded concurrently (also bounded by
    /// the shared `uploadSemaphore`, which is the real ceiling across transfers).
    /// Configurable via `applySettings`; the semaphore is kept in lock-step.
    private var partConcurrency = S3Service.defaultUploadConcurrency

    /// Per-request timeout for uploads. Soto's default (20s) is a hard, total
    /// per-request deadline — fine for small interactive calls, but far too tight
    /// for streaming a multi-megabyte part when bandwidth dips, where it surfaces
    /// as `HTTPClientError.deadlineExceeded`. Uploads get a much larger ceiling
    /// (configurable via `applySettings`); `performWithRetry` handles the
    /// genuinely-stuck case.
    private var uploadRequestTimeout: TimeAmount = .seconds(Int64(S3Service.defaultUploadTimeoutSeconds))

    /// The logger handed to every Soto call, and the one the service's own diagnostics go to.
    private let logger = S3Service.makeLogger()

    private nonisolated static func makeLogger() -> Logger {
        var logger = Logger(label: "s3", factory: UnifiedLogHandler.init)
        logger.logLevel = .info
        return logger
    }

    // MARK: Lifecycle (reference-counted session pool)

    /// Opens (or reuses) a session for `connection` and retains one reference to it.
    /// Re-retaining an open connection bumps its count and returns the same handle.
    /// - Parameters:
    ///   - connection: The connection to open.
    ///   - credentials: The secret for a standard connection; ignored for aggregates.
    ///   - memberCredentials: Each aggregate member's secret, keyed by member id.
    /// - Returns: The connection id — the handle for `release` and every data method.
    /// - Throws: `S3Error.invalidConfiguration` when credentials or endpoint fields are
    ///   missing, or the mapped provider error when a client can't be built.
    @discardableResult
    func retain(
        _ connection: Connection,
        credentials: Credentials?,
        memberCredentials: [UUID: Credentials] = [:]
    ) throws -> UUID {
        // INVARIANT: no suspension between reading and mutating `sessions`/`refcount`.
        // `buildMembers` is synchronous, which is exactly what lets `release` evict a
        // session before awaiting its shutdown without racing a concurrent retain.
        let key = connection.id
        if let session = sessions[key] {
            session.refcount += 1
            return key
        }
        let members: [Member]
        do {
            members = try buildMembers(connection, credentials: credentials, memberCredentials: memberCredentials)
        } catch {
            throw S3Error.propagating(error)
        }
        let session = Session(connection: connection, members: members)
        session.refcount = 1
        sessions[key] = session
        return key
    }

    /// Retains an already-open session without credentials, for read-only callers
    /// (preview, Finder drag) that start while the connection is being browsed and
    /// want to keep it alive across a switch. Returns false if it isn't open.
    @discardableResult
    func retainExisting(_ id: UUID) -> Bool {
        guard let session = sessions[id] else { return false }
        session.refcount += 1
        return true
    }

    /// Releases one reference; when the last is dropped the clients are shut down.
    /// The decrement + eviction are done with no suspension and the session is
    /// removed from `sessions` BEFORE the `await shutdown`, so a `retain` for the
    /// same id that interleaves after eviction simply rebuilds a fresh client
    /// rather than handing back one that's being torn down. Idempotent.
    func release(_ id: UUID) async {
        guard let session = sessions[id] else { return }
        session.refcount -= 1
        guard session.refcount <= 0 else { return }
        sessions[id] = nil
        await Self.shutDown(session.allMembers)
    }

    /// Retains each ticket's session, runs `body` with the resulting session handles (in
    /// the same order), then releases every handle — including when a later retain or `body`
    /// itself throws, so a partial open never strands a client.
    /// - Parameters:
    ///   - tickets: The connections to open, each with the credentials to sign its requests.
    ///   - body: The work to run against the retained session handles.
    /// - Returns: Whatever `body` returns.
    /// - Throws: The retain error when a session can't be opened, or anything `body` throws.
    func withSessions<T>(
        _ tickets: [SessionTicket],
        _ body: (_ ids: [UUID]) async throws -> T
    ) async throws -> T {
        var ids: [UUID] = []
        defer { for id in ids { await release(id) } }
        for ticket in tickets { ids.append(try retain(ticket.connection, credentials: ticket.credentials)) }
        return try await body(ids)
    }

    /// Force-closes every session regardless of refcount. For app termination,
    /// after transfers have been cancelled — Soto asserts in `deinit` if a client
    /// is released without `shutdown()`.
    func shutdownAll() async {
        let all = sessions
        sessions = [:]
        for session in all.values {
            await Self.shutDown(session.allMembers)
        }
    }

    /// Points the open sessions for `connection` — its own and, for an aggregate, each
    /// member's standalone session — at its edited configuration, so a saved change takes
    /// effect without waiting for every holder to let go. New requests use clients built from
    /// the new configuration; requests already in flight finish on the old ones, which are
    /// shut down with the session. A session whose new configuration can't produce a client
    /// keeps its current one.
    /// - Parameters:
    ///   - connection: The connection as just saved.
    ///   - credentials: The secret for a standard connection; ignored for aggregates.
    ///   - memberCredentials: Each aggregate member's secret, keyed by member id.
    func reconfigure(
        _ connection: Connection,
        credentials: Credentials?,
        memberCredentials: [UUID: Credentials] = [:]
    ) {
        var targets = [(connection: connection, credentials: credentials, memberCredentials: memberCredentials)]
        for member in connection.members ?? [] {
            targets.append((connection: member.asConnection(parent: connection),
                            credentials: memberCredentials[member.id], memberCredentials: [:]))
        }
        for target in targets {
            guard let session = sessions[target.connection.id] else { continue }
            do {
                let members = try buildMembers(target.connection, credentials: target.credentials,
                                               memberCredentials: target.memberCredentials)
                session.reconfigure(target.connection, members: members)
            } catch {
                logger.error("Kept the previous clients for \(target.connection.name): \(S3Error.message(for: error))")
            }
        }
    }

    private func session(for id: UUID) throws -> Session {
        guard let session = sessions[id] else { throw S3Error.notConnected }
        return session
    }

#if DEBUG
    /// The number of outstanding references to `id`'s session.
    /// - Parameter id: The connection id handed back by `retain`.
    /// - Returns: The reference count, or 0 when no session is open for `id`.
    func referenceCount(for id: UUID) -> Int { sessions[id]?.refcount ?? 0 }

    /// The connection ids of every currently open session.
    var openSessionIDs: Set<UUID> { Set(sessions.keys) }

    /// How many clients `reconfigure` has retired in `id`'s session, still awaiting its close.
    /// - Parameter id: The connection id handed back by `retain`.
    /// - Returns: The retired client count, or 0 when no session is open for `id`.
    func retiredClientCount(for id: UUID) -> Int { sessions[id]?.retiredMembers.count ?? 0 }
#endif

    /// Builds one client per member (or a single member for a normal connection),
    /// reusing `S3ServiceFactory.make` via each member's synthesized connection.
    private func buildMembers(
        _ connection: Connection,
        credentials: Credentials?,
        memberCredentials: [UUID: Credentials]
    ) throws -> [Member] {
        if connection.isAggregate {
            // Accumulate rather than `map`, so a member that fails partway can hand the
            // clients already built to `shutDown`. Soto asserts in `deinit` if an
            // `AWSClient` is released without `shutdown()`, so dropping them would trade
            // a configuration error for a crash.
            var built: [Member] = []
            do {
                for member in connection.members ?? [] {
                    let label = member.displayLabel(parent: connection) ?? "Region"
                    guard let creds = memberCredentials[member.id] else {
                        throw S3Error.invalidConfiguration("Missing credentials for region “\(label)”.")
                    }
                    let memberConnection = member.asConnection(parent: connection)
                    let clients = try S3ServiceFactory.make(connection: memberConnection, credentials: creds)
                    built.append(Member(id: member.id, label: label, connection: memberConnection, clients: clients))
                }
            } catch {
                // Detached and unawaited: `retain` must not suspend between reading and
                // mutating `sessions`, which is what lets `release` evict safely.
                let orphans = built
                Task.detached { await Self.shutDown(orphans) }
                throw error
            }
            return built
        } else {
            guard let credentials else {
                throw S3Error.invalidConfiguration("No saved credentials for this connection.")
            }
            let clients = try S3ServiceFactory.make(connection: connection, credentials: credentials)
            return [Member(id: connection.id, label: connection.name, connection: connection, clients: clients)]
        }
    }

    /// Shuts down each member's clients in turn.
    ///
    /// `nonisolated` so it can also run detached, off the actor, when abandoning clients
    /// built by a partially-failed `buildMembers`.
    /// - Parameter members: The members whose clients should be shut down.
    private nonisolated static func shutDown(_ members: [Member]) async {
        for member in members {
            await member.clients.shutDown()
        }
    }

    // MARK: Per-bucket region routing

    /// The S3 service to use for `bucket` in `session`. Aggregate connections route
    /// straight to the owning member (its endpoint is already region-pinned).
    /// Otherwise, for multi-region providers, this detects (and caches) the
    /// bucket's region and builds a client targeting the matching regional endpoint.
    private func s3(forBucket bucket: String, memberID: UUID?, session: Session) async -> S3 {
        if session.connection.isAggregate {
            let id = memberID ?? session.bucketOwner[bucket]
            if let id, let member = session.membersByID[id] { return member.clients.s3 }
            return session.members[0].clients.s3 // shouldn't happen; safe fallback
        }

        let member = session.members[0]
        guard member.connection.preset.supportsPerBucketRegion else { return member.clients.s3 }

        if let region = session.bucketRegions[bucket] { return regionClient(region, member: member, session: session) }
        let probed = await probeRegion(forBucket: bucket, member: member, session: session)
        // Read the member again: a `reconfigure` during the probe replaces the clients, and a
        // regional client cached on the retired ones would outlive the edit.
        let current = session.members[0]
        if let probed { return regionClient(probed, member: current, session: session) }
        return current.clients.s3 // detection failed; fall back to the configured region
    }

    /// The `S3` client to use for an operation on `bucket`, resolving the session and
    /// routing to the right member/region. Shared preamble for the data methods below.
    /// - Parameters:
    ///   - connectionID: The open connection to operate on.
    ///   - bucket: The bucket the operation targets.
    ///   - memberID: The owning member for an aggregate connection, if known.
    /// - Returns: The `S3` client to use.
    private func resolveS3(connectionID: UUID, bucket: String, memberID: UUID?) async throws -> S3 {
        let session = try session(for: connectionID)
        return await s3(forBucket: bucket, memberID: memberID, session: session)
    }

    /// Runs `body` against the client that serves `bucket`, mapping any failure to a
    /// user-facing `S3Error` (a cancellation propagates unchanged).
    /// - Parameters:
    ///   - connectionID: The open session to route through.
    ///   - bucket: The bucket the operation targets.
    ///   - memberID: The owning member for an aggregate connection, if any.
    ///   - body: The work to run against the resolved client.
    /// - Returns: Whatever `body` returns.
    /// - Throws: `CancellationError` when cancelled, otherwise the mapped `S3Error`.
    private func withS3<T>(
        connectionID: UUID, bucket: String, memberID: UUID?,
        _ body: (S3) async throws -> T
    ) async throws -> T {
        let s3 = try await resolveS3(connectionID: connectionID, bucket: bucket, memberID: memberID)
        do {
            return try await body(s3)
        } catch {
            throw S3Error.propagating(error)
        }
    }

    /// Resolves (and caches) a bucket's region, coalescing concurrent probes for the
    /// same bucket onto a single in-flight task.
    private func probeRegion(forBucket bucket: String, member: Member, session: Session) async -> String? {
        if let cached = session.bucketRegions[bucket] { return cached }
        if let existing = session.bucketRegionProbes[bucket] { return await existing.value }

        let connection = member.connection
        let task = Task { await BucketRegionProbe.region(forBucket: bucket, connection: connection) }
        session.bucketRegionProbes[bucket] = task
        let region = await task.value
        session.bucketRegionProbes[bucket] = nil
        if let region {
            logger.info("Detected region \(region) for bucket \(bucket)")
            session.bucketRegions[bucket] = region
        }
        return region
    }

    private func regionClient(_ region: String, member: Member, session: Session) -> S3 {
        if let cached = session.regionClients[region] { return cached }
        let s3 = S3ServiceFactory.service(client: member.clients.client, connection: member.connection, regionOverride: region)
        session.regionClients[region] = s3
        return s3
    }

    // MARK: Test connection

    /// Verifies credentials/endpoint using a throwaway client. Lists buckets, or
    /// heads the default bucket when one is set. Always shuts the temp client down.
    /// - Parameters:
    ///   - connection: The connection whose endpoint/credentials to verify.
    ///   - credentials: The access key and secret to sign the probe with.
    /// - Throws: An `S3Error` when the probe fails (bad credentials, unreachable endpoint, …).
    func testConnection(_ connection: Connection, credentials: Credentials) async throws {
        let built = try S3ServiceFactory.make(connection: connection, credentials: credentials)
        defer { await built.shutDown() }
        do {
            if let bucket = connection.defaultBucket?.trimmed, !bucket.isEmpty {
                _ = try await built.s3.headBucket(.init(bucket: bucket), logger: logger)
            } else {
                _ = try await built.s3.listBuckets(.init(), logger: logger)
            }
        } catch {
            throw S3Error.propagating(error)
        }
    }

    // MARK: Reads

    /// Lists the contents of a location: buckets at the root, otherwise the
    /// folded folders + objects of a bucket/prefix.
    /// - Parameters:
    ///   - location: The location to list.
    ///   - forceRefresh: Skips the cache and re-fetches from the server when `true`.
    /// - Returns: The listed items plus any non-fatal notice.
    /// - Throws: An `S3Error` when the connection isn't open or the listing fails.
    func list(_ location: S3Location, forceRefresh: Bool = false) async throws -> S3Listing {
        let session = try session(for: location.connectionID)
        if !forceRefresh, let cached = session.listings.listing(for: location) {
            return cached
        }
        let generation = session.listings.generation
        let listing: S3Listing
        if let bucket = location.bucket {
            let result = try await withS3(connectionID: location.connectionID, bucket: bucket,
                                          memberID: location.memberID) { s3 in
                try await performList(s3, bucket: bucket, prefix: location.prefix, memberID: location.memberID)
            }
            listing = S3Listing(
                items: result.items,
                notice: result.incomplete
                    ? "This folder has more items than are shown — the server stopped paging without a continuation token."
                    : nil
            )
        } else {
            listing = try await bucketsListing(session)
        }
        // Not cached when the cache was invalidated meanwhile: a write or a reconfigure that
        // finished during the fetch may not be reflected in it.
        if session.listings.generation == generation {
            session.listings.store(listing, for: location)
        }
        return listing
    }

    /// Lists buckets, degrading gracefully: if the key can't `ListBuckets` (common
    /// for bucket-scoped credentials, e.g. Cloudflare R2) but a default bucket is
    /// configured, surface just that bucket with a notice rather than failing the
    /// whole view — so the user can still reach the bucket they *can* access.
    private func bucketsListing(_ session: Session) async throws -> S3Listing {
        if session.connection.isAggregate {
            return try await aggregateBucketsListing(session)
        }
        do {
            return S3Listing(items: try await listBuckets(member: session.members[0], tagMemberID: nil), notice: nil)
        } catch let error as S3Error {
            if case .accessDenied = error,
               let fallback = session.connection.defaultBucket?.trimmed, !fallback.isEmpty {
                let bucket = S3Item(kind: .bucket, name: fallback, key: "", bucket: fallback)
                return S3Listing(
                    items: [bucket],
                    notice: "Couldn’t list all buckets — this key may lack the ListBuckets permission. Showing your configured bucket only."
                )
            }
            throw error
        }
    }

    /// Aggregate connections: list every member's buckets concurrently and union
    /// them, tagging each with its owning member. Members that fail contribute a
    /// notice instead of failing the whole view; if *all* fail, the error surfaces.
    private func aggregateBucketsListing(_ session: Session) async throws -> S3Listing {
        // Carry an error *message* (Sendable) rather than the error itself, since
        // `Result<_, any Error>` can't cross the task-group boundary under Swift 6.
        let results = await withTaskGroup(of: (UUID, [S3Item], String?).self) { group in
            for member in session.members {
                group.addTask {
                    do { return (member.id, try await self.listBuckets(member: member, tagMemberID: member.id), nil) }
                    catch { return (member.id, [], S3Error.message(for: error)) }
                }
            }
            var collected: [UUID: (items: [S3Item], error: String?)] = [:]
            for await (id, items, error) in group { collected[id] = (items, error) }
            return collected
        }

        var items: [S3Item] = []
        var owner: [String: UUID] = [:]
        var notices: [String] = []
        var failures = 0
        for member in session.members {   // members' order = stable display order
            let result = results[member.id]
            if result == nil || result?.error != nil {
                failures += 1
                let label = member.label.trimmed.isEmpty ? "a region" : member.label
                notices.append("Couldn’t list buckets for \(label).")
            } else if let buckets = result?.items {
                items.append(contentsOf: buckets)
                for bucket in buckets { owner[bucket.name] = member.id }
            }
        }
        // Merge (rather than replace) so a transient single-member failure doesn't drop
        // the bucket→owner routing hints learned from an earlier successful list.
        for (bucketName, ownerID) in owner { session.bucketOwner[bucketName] = ownerID }
        if failures == session.members.count {
            throw S3Error.underlying(notices.isEmpty ? "Couldn’t list buckets." : notices.joined(separator: "\n"))
        }
        return S3Listing(items: items, notice: notices.isEmpty ? nil : notices.joined(separator: "\n"))
    }

    /// Every object key under `prefix`, listed recursively (no delimiter).
    /// - Parameters:
    ///   - connectionID: The open session to list through.
    ///   - bucket: The bucket to list.
    ///   - prefix: The prefix to list under; "" lists the whole bucket.
    ///   - memberID: The owning member for an aggregate connection, if any.
    /// - Returns: The keys found, their objects' sizes and storage classes, and whether they
    ///   cover the whole prefix. Callers that write or delete based on the result should take it
    ///   via `KeyListing.requireComplete(for:)`.
    /// - Throws: The mapped `S3Error` when the listing fails.
    func listAllKeys(connectionID: UUID, bucket: String, prefix: String, memberID: UUID? = nil) async throws -> KeyListing {
        try await withS3(connectionID: connectionID, bucket: bucket, memberID: memberID) { s3 in
            var keys: Set<String> = []
            var sizes: [String: Int64] = [:]
            var storageClasses: [String: String] = [:]
            let incomplete = try await paginateObjects(s3, bucket: bucket, prefix: prefix) { output in
                for object in output.contents ?? [] {
                    guard let rawKey = object.key else { continue }
                    let key = Self.decode(rawKey, encoding: output.encodingType)
                    keys.insert(key)
                    if let size = object.size { sizes[key] = size }
                    if let storageClass = object.storageClass { storageClasses[key] = storageClass.rawValue }
                }
            }
            if incomplete {
                logger.warning("listAllKeys: provider reported truncated results with no continuation token for bucket \(bucket); key set may be incomplete")
            }
            return KeyListing(keys: keys, sizes: sizes, storageClasses: storageClasses, isComplete: !incomplete)
        }
    }

    /// Drops the cached listing for a location, so its next `list` refetches.
    /// - Parameter location: The location to evict (call after a write under it).
    func invalidate(_ location: S3Location) {
        sessions[location.connectionID]?.listings.invalidate(for: location)
    }

    /// Drops every cached listing for a connection, so its next `list` refetches.
    /// - Parameter connectionID: The connection whose listings to evict (e.g. after a
    ///   folder delete, which removes nested prefixes too).
    func invalidateAll(connectionID: UUID) {
        sessions[connectionID]?.listings.invalidateAll()
    }

    /// Lists one member's buckets, tagging each with `tagMemberID` (the member's id
    /// for an aggregate connection, `nil` otherwise). `nonisolated`, as it touches no actor
    /// state: the aggregate fan-out's child tasks then run it where they are, rather than each
    /// hopping onto the actor to decode its response.
    private nonisolated func listBuckets(member: Member, tagMemberID: UUID?) async throws -> [S3Item] {
        do {
            let output = try await member.clients.s3.listBuckets(.init(), logger: logger)
            return (output.buckets ?? []).compactMap { bucket in
                guard let name = bucket.name else { return nil }
                return S3Item(
                    kind: .bucket,
                    name: name,
                    key: "",
                    bucket: name,
                    memberID: tagMemberID,
                    lastModified: bucket.creationDate
                )
            }
        } catch {
            throw S3Error.propagating(error)
        }
    }

    /// Pages `ListObjectsV2` over `prefix`, invoking `handle` for each page. Requests
    /// are fixed at 1000 URL-encoded keys; pass `delimiter` to fold common prefixes
    /// (folder listing) or omit it to recurse over every key.
    /// - Parameters:
    ///   - s3: The client to list through.
    ///   - bucket: The bucket to list.
    ///   - prefix: The key prefix to list under ("" for the bucket root).
    ///   - delimiter: The folder delimiter, or `nil` to list every key recursively.
    ///   - handle: Invoked once per page with that page's raw output.
    /// - Returns: `true` when the provider reported more results but returned no
    ///   continuation token, so the listing is incomplete.
    private func paginateObjects(
        _ s3: S3,
        bucket: String,
        prefix: String,
        delimiter: String? = nil,
        handle: (S3.ListObjectsV2Output) -> Void
    ) async throws -> Bool {
        var token: String?
        var incomplete = false
        repeat {
            let request = S3.ListObjectsV2Request(
                bucket: bucket,
                continuationToken: token,
                delimiter: delimiter,
                encodingType: .url,
                maxKeys: 1000,
                prefix: prefix.isEmpty ? nil : prefix
            )
            let output = try await s3.listObjectsV2(request, logger: logger)
            handle(output)
            if output.isTruncated == true {
                token = output.nextContinuationToken
                // Truncated but no token to continue with: we can't fetch the rest, so
                // flag it rather than pretend the (partial) listing is complete.
                if token == nil { incomplete = true }
            } else {
                token = nil
            }
        } while token != nil
        return incomplete
    }

    /// Pages through one folder level, folding common prefixes into folders and
    /// direct objects into files. `incomplete` is true when the provider reported more
    /// results but returned no continuation token (some non-AWS gateways do this), so
    /// the caller can warn instead of silently showing a partial listing.
    /// - Parameters:
    ///   - s3: The regional service to list through.
    ///   - bucket: The bucket to list.
    ///   - prefix: The folder prefix to list under ("" for the bucket root).
    ///   - memberID: The owning member tagged onto each returned item, for aggregate routing.
    /// - Returns: The folded folders + objects, and whether the listing was truncated without
    ///   a continuation token.
    /// - Throws: The listing error from the underlying pagination.
    private func performList(_ s3: S3, bucket: String, prefix: String, memberID: UUID?) async throws -> (items: [S3Item], incomplete: Bool) {
        var folders: [S3Item] = []
        var files: [S3Item] = []
        let incomplete = try await paginateObjects(s3, bucket: bucket, prefix: prefix, delimiter: S3Path.delimiter) { output in
            let encoding = output.encodingType

            for commonPrefix in output.commonPrefixes ?? [] {
                guard let raw = commonPrefix.prefix else { continue }
                let decoded = Self.decode(raw, encoding: encoding)
                let name = S3Path.folderName(forCommonPrefix: decoded, underPrefix: prefix)
                guard !name.isEmpty else { continue }
                folders.append(S3Item(kind: .folder, name: name, key: decoded, bucket: bucket, memberID: memberID))
            }

            for object in output.contents ?? [] {
                guard let rawKey = object.key else { continue }
                let key = Self.decode(rawKey, encoding: encoding)
                if S3Path.isFolderMarker(key: key, forPrefix: prefix) { continue }
                let name = S3Path.leafName(ofKey: key, underPrefix: prefix)
                guard !name.isEmpty else { continue }
                files.append(S3Item(
                    kind: .object,
                    name: name,
                    key: key,
                    bucket: bucket,
                    memberID: memberID,
                    size: object.size,
                    lastModified: object.lastModified,
                    eTag: object.eTag,
                    storageClass: object.storageClass?.rawValue
                ))
            }
        }

        // Final ordering (folder pinning + the active column sort) is applied by
        // the view model, so don't sort again here.
        return (folders + files, incomplete)
    }

    private nonisolated static func decode(_ value: String, encoding: S3.EncodingType?) -> String {
        guard encoding == .url else { return value }
        // `encoding-type=url` is form-style on many providers: a space comes back
        // as "+", while a literal "+" arrives as "%2B". Replace "+" before
        // percent-decoding so "%2B" round-trips to "+" correctly.
        return value.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? value
    }

    // MARK: Object metadata & download

    /// Extended metadata for an object (content type, user metadata, …), via `headObject`.
    /// - Parameters:
    ///   - connectionID: The open connection to read through.
    ///   - bucket: The object's bucket.
    ///   - key: The object's key.
    ///   - memberID: The owning member for an aggregate connection, if any.
    /// - Returns: The object's extended metadata.
    /// - Throws: An `S3Error` when the connection isn't open or the head request fails.
    func metadata(connectionID: UUID, bucket: String, key: String, memberID: UUID? = nil) async throws -> ObjectMetadata {
        try await withS3(connectionID: connectionID, bucket: bucket, memberID: memberID) { s3 in
            let out = try await s3.headObject(.init(bucket: bucket, key: key), logger: logger)
            return ObjectMetadata(
                headers: ObjectHeaders(out),
                contentLength: out.contentLength,
                eTag: out.eTag,
                lastModified: out.lastModified,
                storageClass: out.storageClass?.rawValue
            )
        }
    }

    /// Streams an object to `fileURL`, reporting fractional progress (0...1).
    /// Cancellable; a partial file is removed on failure or cancellation.
    /// - Parameters:
    ///   - connectionID: The open connection to read through.
    ///   - bucket: The object's bucket.
    ///   - key: The object's key.
    ///   - fileURL: The local destination to write the object to.
    ///   - memberID: The owning member for an aggregate connection, if any.
    ///   - onProgress: Invoked with the fraction downloaded (0...1) as bytes arrive.
    /// - Returns: The object's headers, for a copy to carry them over.
    /// - Throws: An `S3Error` when the connection isn't open or the download fails, or
    ///   `CancellationError` when cancelled.
    @discardableResult
    func download(
        connectionID: UUID,
        bucket: String,
        key: String,
        to fileURL: URL,
        memberID: UUID? = nil,
        onProgress: @Sendable (Double) -> Void
    ) async throws -> ObjectHeaders {
        let s3 = try await resolveS3(connectionID: connectionID, bucket: bucket, memberID: memberID)
        return try await ResumableDownloader.download(s3, bucket: bucket, key: key, to: fileURL,
                                                      logger: logger, onProgress: onProgress)
    }

    // MARK: Upload

    /// The size past which a file is uploaded in parts rather than with one `putObject`.
    private static let multipartThreshold: Int64 = 16 * 1024 * 1024

    /// Uploads a local file to `bucket`/`key`, reporting fractional progress.
    /// Small files use a single `putObject`; larger files use multipart with
    /// per-part progress and abort-on-failure. Cancellable.
    /// - Parameters:
    ///   - connectionID: The open connection to upload through.
    ///   - localURL: The file to upload.
    ///   - bucket: The bucket to upload into.
    ///   - key: The key to upload to.
    ///   - headers: The headers the new object carries — at least its content type.
    ///   - storageClass: The storage class to put it in, by name, when it should keep one a copy's
    ///     source was in; `nil` (like "STANDARD", or a class Soto can't name) means the default.
    ///   - memberID: The owning member for an aggregate connection, if any.
    ///   - onProgress: Invoked with the fraction uploaded (0...1).
    /// - Throws: The raw failure, unmapped, so the transfer layer can classify it.
    func upload(
        connectionID: UUID,
        localURL: URL,
        bucket: String,
        key: String,
        headers: ObjectHeaders,
        storageClass: String? = nil,
        memberID: UUID? = nil,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let storageClass = Self.storageClassToKeep(storageClass)
        // Uploads stream large request bodies (up to a full part) and must
        // survive transient network blips across very long transfers, so they use
        // a far more generous per-request timeout than interactive reads and retry
        // each request on transient transport failures (see `performWithRetry`).
        let s3 = try await resolveS3(connectionID: connectionID, bucket: bucket, memberID: memberID)
            .with(timeout: uploadRequestTimeout)
        let size = UploadEnumerator.fileSize(of: localURL)
        // Errors propagate raw (not mapped to `S3Error`) so the transfer layer can
        // classify them — skip just this file vs. abort the whole folder.
        if size > Self.multipartThreshold {
            // Parts upload concurrently — bounded by `partConcurrency` and the shared upload
            // semaphore — each reading its own byte range and retrying independently.
            try await multipartUpload(
                .init(bucket: bucket, key: key, headers: headers, storageClass: storageClass),
                s3: s3, ranges: Self.uploadPartRanges(forSize: size),
                concurrency: partConcurrency, onProgress: onProgress
            ) { number, range, uploadId in
                try await self.uploadPart(number, of: range, from: localURL, s3: s3,
                                          bucket: bucket, key: key, uploadId: uploadId)
            }
        } else {
            // The permit comes before the read, as for a multipart part: a folder upload starts
            // many files at once, and reading each before queueing for a permit would hold all
            // of their bodies in memory together.
            try await uploadSemaphore.wait()
            defer { await uploadSemaphore.signal() }
            let data = try await Self.readFile(localURL)
            try await performWithRetry("putObject \(key)") {
                _ = try await s3.putObject(.init(
                    body: AWSHTTPBody(bytes: data), bucket: bucket, contentLength: Int64(data.count),
                    key: key, headers: headers, storageClass: storageClass
                ), logger: self.logger)
            }
        }
        onProgress(1.0)
    }

    /// Uploads `range` of `localURL` as part `number` of the multipart upload `uploadId`, gated
    /// by the shared upload semaphore and retried independently.
    /// - Returns: The part as `CompleteMultipartUpload` lists it.
    /// - Throws: `S3Error.missingPartETag` when the provider returns no ETag for the part.
    private func uploadPart(
        _ number: Int, of range: ClosedRange<Int64>, from localURL: URL,
        s3: S3, bucket: String, key: String, uploadId: String
    ) async throws -> S3.CompletedPart {
        try await uploadSemaphore.wait()
        defer { await uploadSemaphore.signal() }
        let chunk = try await Self.readChunk(localURL, offset: range.lowerBound, length: range.count)
        let output = try await performWithRetry("uploadPart \(number) of \(key)") {
            try await s3.uploadPart(.init(
                body: AWSHTTPBody(bytes: chunk),
                bucket: bucket,
                contentLength: Int64(chunk.count),
                key: key,
                partNumber: number,
                uploadId: uploadId
            ), logger: self.logger)
        }
        return try Self.completedPart(number, eTag: output.eTag, key: key)
    }

    /// The whole of `url`, read off the actor so a file body doesn't hold up other S3 work while
    /// it loads from disk.
    @concurrent private nonisolated static func readFile(_ url: URL) async throws -> Data {
        try Data(contentsOf: url)
    }

    /// `length` bytes of `url` from `offset`, read off the actor like `readFile`.
    @concurrent private nonisolated static func readChunk(_ url: URL, offset: Int64, length: Int) async throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        return try handle.read(upToCount: length) ?? Data()
    }

    /// Applies user-configurable upload tuning. Takes effect for uploads started
    /// after the call; in-flight parts keep their original limit and timeout.
    func applySettings(uploadConcurrency: Int, uploadTimeoutSeconds: Int) async {
        let concurrency = max(1, uploadConcurrency)
        partConcurrency = concurrency
        uploadRequestTimeout = .seconds(Int64(max(1, uploadTimeoutSeconds)))
        await uploadSemaphore.setLimit(concurrency)
    }

    /// Runs `operation` with the shared transient-failure retry policy, on this actor's logger.
    private func performWithRetry<T>(_ label: String, operation: () async throws -> T) async throws -> T {
        try await RetryPolicy.run(label, logger: logger, operation: operation)
    }

    // MARK: Multipart

    /// Runs a multipart upload: starts it with `create`, has `uploadPart` produce one part per
    /// byte range — `concurrency` at a time — and completes it with the parts in order.
    ///
    /// On any failure the upload is aborted before the error propagates. The surrounding task
    /// may already be cancelled (the user cancelled the transfer, or quit), so the abort runs
    /// uncancellably: otherwise Soto short-circuits on the cancelled task and the parts already
    /// sent linger as a billable incomplete upload. The transfer holds a session reference for
    /// its whole duration, so the client can't be evicted out from under the abort.
    /// - Parameters:
    ///   - create: The request that starts the upload, naming its bucket, key, and headers.
    ///   - s3: The client every request goes through.
    ///   - ranges: The parts' byte ranges, in part order.
    ///   - concurrency: The most parts in flight at once.
    ///   - onProgress: Invoked with the fraction of bytes done (0...1) as each part finishes.
    ///   - uploadPart: Produces part `number` (1-based) from `range`, for the upload `uploadId`.
    /// - Throws: `S3Error.multipartUploadFailedToStart` when the provider returns no upload id,
    ///   otherwise the first failure starting the upload, sending a part, or completing it.
    private func multipartUpload(
        _ create: S3.CreateMultipartUploadRequest,
        s3: S3,
        ranges: [ClosedRange<Int64>],
        concurrency: Int,
        onProgress: (Double) -> Void,
        uploadPart: @escaping @Sendable (_ number: Int, _ range: ClosedRange<Int64>,
                                         _ uploadId: String) async throws -> S3.CompletedPart
    ) async throws {
        let bucket = create.bucket, key = create.key
        let started = try await performWithRetry("createMultipartUpload \(key)") {
            try await s3.createMultipartUpload(create, logger: self.logger)
        }
        guard let uploadId = started.uploadId else {
            throw S3Error.multipartUploadFailedToStart
        }

        let totalBytes = ranges.reduce(0) { $0 + $1.count }
        do {
            var parts: [S3.CompletedPart] = []
            var bytesDone = 0
            try await withBoundedTaskGroup(limit: concurrency, items: Array(ranges.enumerated())) { index, range in
                (part: try await uploadPart(index + 1, range, uploadId), bytes: range.count)
            } onResult: { finished in
                parts.append(finished.part)
                bytesDone += finished.bytes
                onProgress(totalBytes > 0 ? Double(bytesDone) / Double(totalBytes) : 1)
            }
            let completion = S3.CompleteMultipartUploadRequest(
                bucket: bucket,
                key: key,
                multipartUpload: .init(parts: parts.sorted { ($0.partNumber ?? 0) < ($1.partNumber ?? 0) }),
                uploadId: uploadId
            )
            // Retried like a part: a transient failure here would otherwise throw away every
            // part already sent.
            _ = try await performWithRetry("completeMultipartUpload \(key)") {
                try await s3.completeMultipartUpload(completion, logger: self.logger)
            }
        } catch {
            await runUncancellableCleanup { [logger] in
                _ = try? await s3.abortMultipartUpload(
                    .init(bucket: bucket, key: key, uploadId: uploadId), logger: logger)
            }
            throw error
        }
    }

    /// Part `number` as `CompleteMultipartUpload` lists it.
    ///
    /// A part with no ETag can't be listed, and completing the upload would fail with an opaque
    /// error — so the real cause, that the provider returned none, is surfaced instead.
    /// - Throws: `S3Error.missingPartETag` when `eTag` is missing or empty.
    private nonisolated static func completedPart(_ number: Int, eTag: String?, key: String) throws -> S3.CompletedPart {
        guard let eTag, !eTag.isEmpty else { throw S3Error.missingPartETag(part: number, key: key) }
        return S3.CompletedPart(eTag: eTag, partNumber: number)
    }

    /// The byte ranges a multipart upload of a `size`-byte file sends, one per part, in order.
    ///
    /// Parts are 16 MiB — each is read into memory whole while it uploads — and grow only for a
    /// file too big to fit S3's 10,000 parts at that size (past about 156 GiB).
    /// - Parameter size: The file's size in bytes.
    /// - Returns: Contiguous ranges covering `0..<size`.
    nonisolated static func uploadPartRanges(forSize size: Int64) -> [ClosedRange<Int64>] {
        partRanges(forSize: size, minimumPartSize: 16 * 1024 * 1024)
    }

    /// The byte ranges a multipart transfer of a `size`-byte object sends, one per part, in
    /// order: parts of `minimumPartSize`, grown as needed to stay within S3's 10,000 parts (the
    /// last part is whatever remains).
    /// - Parameters:
    ///   - size: The object's size in bytes.
    ///   - minimumPartSize: The smallest part to send.
    /// - Returns: Contiguous ranges covering `0..<size`.
    private nonisolated static func partRanges(forSize size: Int64, minimumPartSize: Int64) -> [ClosedRange<Int64>] {
        let maxPartCount: Int64 = 10_000
        let partSize = max(minimumPartSize, (size + maxPartCount - 1) / maxPartCount)
        return stride(from: Int64(0), to: size, by: Int(partSize)).map { start in
            start...(min(start + partSize, size) - 1)
        }
    }

    // MARK: Writes (delete / new folder / rename)

    /// Deletes object keys in batches of up to 1000, reporting the running count
    /// of deleted keys against the total after each batch.
    func deleteObjects(
        connectionID: UUID,
        bucket: String,
        keys: [String],
        memberID: UUID? = nil,
        onProgress: @Sendable (_ deleted: Int, _ total: Int) -> Void = { _, _ in }
    ) async throws {
        guard !keys.isEmpty else { return }
        let total = keys.count
        try await withS3(connectionID: connectionID, bucket: bucket, memberID: memberID) { s3 in
            var index = 0
            while index < keys.count {
                try Task.checkCancellation()
                let chunk = Array(keys[index..<Swift.min(index + 1000, keys.count)])
                let objects = chunk.map { S3.ObjectIdentifier(key: $0) }
                let output = try await s3.deleteObjects(
                    .init(bucket: bucket, delete: .init(objects: objects, quiet: true)), logger: logger)
                // S3 returns 200 even when individual deletes fail; surface those
                // rather than silently leaving objects behind.
                if let errors = output.errors, !errors.isEmpty {
                    let detail = errors.prefix(5)
                        .map { "\($0.key ?? "?"): \($0.message ?? $0.code ?? "unknown error")" }
                        .joined(separator: "\n")
                    logger.error("deleteObjects reported \(errors.count) error(s): \(detail)")
                    throw S3Error.deleteFailed(count: errors.count, detail: detail)
                }
                index += chunk.count
                onProgress(index, total)
            }
        }
    }

    /// Deletes items: objects directly, folders by removing everything under
    /// their prefix (plus the folder marker). Reports progress: `total == 0`
    /// while the folder contents are still being enumerated, then the running
    /// deleted/total counts as batches complete.
    func delete(
        connectionID: UUID,
        bucket: String,
        items: [S3Item],
        memberID: UUID? = nil,
        onProgress: @Sendable (_ deleted: Int, _ total: Int) -> Void = { _, _ in }
    ) async throws {
        onProgress(0, 0)
        var keys: [String] = []
        for item in items {
            try Task.checkCancellation()
            switch item.kind {
            case .object:
                keys.append(item.key)
            case .folder:
                let listing = try await listAllKeys(connectionID: connectionID, bucket: bucket, prefix: item.key, memberID: memberID)
                keys.append(contentsOf: try listing.requireComplete(for: "delete “\(item.name)”"))
                keys.append(item.key)
            case .bucket:
                continue
            }
        }
        // Dedupe so a folder marker isn't listed twice.
        try await deleteObjects(connectionID: connectionID, bucket: bucket, keys: Array(Set(keys)), memberID: memberID, onProgress: onProgress)
    }

    /// Creates a folder as a zero-byte marker object whose key ends in "/".
    func createFolder(connectionID: UUID, bucket: String, parentPrefix: String, name: String, memberID: UUID? = nil) async throws {
        guard !S3Path.isBlank(name: name) else {
            throw S3Error.invalidConfiguration("Enter a folder name.")
        }
        let key = S3Path.join(prefix: parentPrefix, name: name.trimmed, isFolder: true)
        try await withS3(connectionID: connectionID, bucket: bucket, memberID: memberID) { s3 in
            _ = try await s3.putObject(
                .init(body: AWSHTTPBody(bytes: Data()), bucket: bucket, contentLength: 0, key: key),
                logger: logger)
        }
    }

    /// Copies a single object server-side within `bucket`. Used by same-bucket move and rename;
    /// `TransferEngine` expands the selection, scans for conflicts, runs several of these at
    /// once, and deletes the sources.
    func copyObject(connectionID: UUID, bucket: String, sourceKey: String, destinationKey: String,
                    storageClass: String? = nil, memberID: UUID? = nil,
                    onProgress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        try await copyObject(connectionID: connectionID, sourceBucket: bucket, sourceKey: sourceKey,
                             destBucket: bucket, destinationKey: destinationKey, storageClass: storageClass,
                             memberID: memberID, onProgress: onProgress)
    }

    /// Per-request deadline for a server-side copy. The response only arrives once the provider
    /// has finished copying, which takes as long as the object needs (up to 5 GB per request)
    /// at the provider's own pace — and longer still with other copies running alongside — so
    /// Soto's default 20 s total deadline cuts large copies off.
    private static let serverCopyTimeout: TimeAmount = .minutes(10)

    /// The most one `CopyObject` request can copy (5 GiB). A bigger object is copied in parts.
    private static let maxSingleCopySize: Int64 = 5 * 1024 * 1024 * 1024

    /// Parts of one multipart copy in flight at once.
    private static let copyPartConcurrency = 4

    /// Copies a single object server-side between two buckets on the same connection, so a
    /// bucket-to-bucket transfer doesn't have to round-trip its bytes through the client.
    /// The request targets the destination bucket (whose region resolves the client) and
    /// names the source in the copy-source header; S3 pulls cross-region on the server side.
    ///
    /// An object over 5 GiB, too big for one copy request, is copied in parts instead — still
    /// on the server (see `copyInParts`).
    ///
    /// A copy request lands in the default storage class unless it names one, so a move or rename
    /// would quietly turn, say, an Infrequent Access object into a Standard one. Passing the
    /// source's `storageClass` keeps it where it was.
    /// - Parameters:
    ///   - connectionID: The open session to copy through.
    ///   - sourceBucket: The bucket holding the object.
    ///   - sourceKey: The object's key.
    ///   - destBucket: The bucket to copy into.
    ///   - destinationKey: The key to copy to.
    ///   - storageClass: The source's storage class, by name, as its listing reported it; `nil`
    ///     (like "STANDARD", or a class Soto can't name) means the default.
    ///   - memberID: The owning member for an aggregate connection, if any.
    ///   - onProgress: Invoked with the fraction copied (0...1) as a multipart copy's parts
    ///     finish. A single-request copy has nothing to report until it returns.
    /// - Throws: `CancellationError` when cancelled, otherwise the mapped `S3Error`.
    func copyObject(connectionID: UUID, sourceBucket: String, sourceKey: String,
                    destBucket: String, destinationKey: String, storageClass: String? = nil,
                    memberID: UUID? = nil,
                    onProgress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        let copySource = Self.copySource(bucket: sourceBucket, key: sourceKey)
        do {
            try await withS3(connectionID: connectionID, bucket: destBucket, memberID: memberID) { s3 in
                _ = try await s3.with(timeout: Self.serverCopyTimeout).copyObject(
                    .init(bucket: destBucket, copySource: copySource, key: destinationKey,
                          storageClass: Self.storageClassToKeep(storageClass)),
                    logger: logger)
            }
        } catch let copyError {
            if copyError is CancellationError { throw copyError }
            // One request copies at most 5 GiB. Rather than read that out of the error, which
            // every provider words differently, ask the source how big it is: past the limit it
            // is copied in parts; otherwise the copy failed for a reason of its own.
            let source: S3.HeadObjectOutput
            do {
                source = try await withS3(connectionID: connectionID, bucket: sourceBucket, memberID: memberID) { s3 in
                    try await s3.headObject(.init(bucket: sourceBucket, key: sourceKey), logger: logger)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw copyError
            }
            guard let size = source.contentLength, size > Self.maxSingleCopySize else { throw copyError }
            logger.info("Copying \(sourceKey) (\(size) bytes) to \(destinationKey) in parts")
            do {
                // The head's storage class is the authoritative one; it leaves it out for Standard.
                try await copyInParts(connectionID: connectionID, copySource: copySource, source: source,
                                      size: size, storageClass: source.storageClass?.rawValue ?? storageClass,
                                      sourceBucket: sourceBucket, sourceKey: sourceKey,
                                      destBucket: destBucket, destinationKey: destinationKey,
                                      memberID: memberID, onProgress: onProgress)
            } catch {
                throw S3Error.propagating(error)
            }
        }
    }

    /// Copies an object too big for one `CopyObject` request: a multipart upload whose parts the
    /// server copies from byte ranges of the source (`UploadPartCopy`), several at a time.
    ///
    /// A multipart upload doesn't carry the source's headers and tags over the way `CopyObject`
    /// does, so they're set on the new upload from `source`, along with its storage class. Every
    /// part names the source's ETag, so an object replaced mid-copy fails the copy rather than
    /// mixing two versions. On failure the upload is aborted, as for an upload, so no billable
    /// parts linger.
    private func copyInParts(
        connectionID: UUID, copySource: String, source: S3.HeadObjectOutput, size: Int64,
        storageClass: String?, sourceBucket: String, sourceKey: String, destBucket: String,
        destinationKey: String, memberID: UUID?, onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let tagging = try await tagging(of: source, bucket: sourceBucket, key: sourceKey,
                                        connectionID: connectionID, memberID: memberID)
        let s3 = try await resolveS3(connectionID: connectionID, bucket: destBucket, memberID: memberID)
            .with(timeout: Self.serverCopyTimeout)
        let eTag = source.eTag
        try await multipartUpload(
            .init(bucket: destBucket, key: destinationKey, headers: ObjectHeaders(source),
                  storageClass: Self.storageClassToKeep(storageClass), tagging: tagging),
            s3: s3, ranges: Self.copyPartRanges(forSize: size),
            concurrency: Self.copyPartConcurrency, onProgress: onProgress
        ) { number, range, uploadId in
            try await self.copyPart(number, of: range, from: copySource, ifMatch: eTag, s3: s3,
                                    bucket: destBucket, key: destinationKey, uploadId: uploadId)
        }
    }

    /// Has the server copy one byte range of the source into part `number` of a multipart copy,
    /// retried on transient failures like an upload part.
    /// - Returns: The part as `CompleteMultipartUpload` lists it.
    /// - Throws: `S3Error.missingPartETag` when the provider returns no ETag for the part.
    private func copyPart(
        _ number: Int, of range: ClosedRange<Int64>, from copySource: String, ifMatch eTag: String?,
        s3: S3, bucket: String, key: String, uploadId: String
    ) async throws -> S3.CompletedPart {
        let output = try await performWithRetry("uploadPartCopy \(number) of \(key)") {
            try await s3.uploadPartCopy(.init(
                bucket: bucket,
                copySource: copySource,
                copySourceIfMatch: eTag,
                copySourceRange: "bytes=\(range.lowerBound)-\(range.upperBound)",
                key: key,
                partNumber: number,
                uploadId: uploadId
            ), logger: self.logger)
        }
        return try Self.completedPart(number, eTag: output.copyPartResult.eTag, key: key)
    }

    /// The tags of `source` in the query-string form `CreateMultipartUpload` takes, or `nil` when
    /// it has none — read only when its `tagCount` says there are some, so the usual untagged
    /// object costs no extra request.
    private func tagging(of source: S3.HeadObjectOutput, bucket: String, key: String,
                         connectionID: UUID, memberID: UUID?) async throws -> String? {
        guard let count = source.tagCount, count > 0 else { return nil }
        let output = try await withS3(connectionID: connectionID, bucket: bucket, memberID: memberID) { s3 in
            try await s3.getObjectTagging(.init(bucket: bucket, key: key), logger: logger)
        }
        return Self.taggingQuery(output.tagSet.map { (key: $0.key, value: $0.value) })
    }

    /// The byte ranges a multipart copy of a `size`-byte object copies, one per part, in order.
    ///
    /// Parts are at least 512 MiB — no bytes pass through the client, so bigger parts only mean
    /// fewer requests — and grow as needed to stay within S3's 10,000 parts. A 5 TiB object, the
    /// largest S3 stores, needs about 525 MiB parts, far below the 5 GiB a part may be.
    /// - Parameter size: The object's size in bytes.
    /// - Returns: Contiguous ranges covering `0..<size`.
    nonisolated static func copyPartRanges(forSize size: Int64) -> [ClosedRange<Int64>] {
        partRanges(forSize: size, minimumPartSize: 512 * 1024 * 1024)
    }

    /// Tags as a URL query string — `key=value&…`, both sides percent-encoded — the form the
    /// `x-amz-tagging` header takes.
    nonisolated static func taggingQuery(_ tags: [(key: String, value: String)]) -> String {
        tags.map { tag in
            let key = tag.key.addingPercentEncoding(withAllowedCharacters: unreserved) ?? tag.key
            let value = tag.value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? tag.value
            return "\(key)=\(value)"
        }.joined(separator: "&")
    }

    /// RFC 3986 unreserved characters, the only ones safe to leave unescaped in a header value
    /// that carries a key. (`addingPercentEncoding` escapes non-ASCII whatever the set allows.)
    private nonisolated static let unreserved: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    /// Characters left unescaped in a copy-source header: the unreserved ones plus the `/` path
    /// separator. Deliberately stricter than `.urlPathAllowed`, which leaves sub-delimiters like
    /// `+ ? # & =` unescaped and can misroute keys containing them.
    private nonisolated static let copySourceAllowed = unreserved.union(CharacterSet(charactersIn: "/"))

    /// Builds the percent-encoded `bucket/key` value for a copy-source header.
    nonisolated static func copySource(bucket: String, key: String) -> String {
        let raw = "\(bucket)/\(key)"
        return raw.addingPercentEncoding(withAllowedCharacters: copySourceAllowed) ?? raw
    }

    /// The storage classes a write names to keep an object in: the ones an ordinary bucket lets
    /// you choose besides Standard.
    ///
    /// Standard *is* the default, so it is never named, which keeps the common request exactly as
    /// it always was. Nor is a class that is the only one its kind of bucket has — Express One
    /// Zone, Outposts, Snow, FSx — since there it's the default too, and naming it would have a
    /// copy into an ordinary bucket refused.
    private nonisolated static let storageClassesToKeep: Set<S3.StorageClass> = [
        .standardIa, .onezoneIa, .intelligentTiering, .glacierIr, .glacier, .deepArchive, .reducedRedundancy,
    ]

    /// The storage class a write should name so the new object stays in the class `name`, or
    /// `nil` to leave it to the default (see `storageClassesToKeep`). A class Soto doesn't know is
    /// left to the default too, rather than guessed at.
    /// - Parameter name: A storage class as a listing or head reports it, e.g. "STANDARD_IA".
    /// - Returns: The class to request, or `nil` for the default.
    nonisolated static func storageClassToKeep(_ name: String?) -> S3.StorageClass? {
        guard let name, let storageClass = S3.StorageClass(rawValue: name.uppercased()),
              storageClassesToKeep.contains(storageClass)
        else { return nil }
        return storageClass
    }
}
