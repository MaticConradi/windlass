//
//  LocalS3.swift
//  WindlassTests
//

import AppKit
import Foundation
import Synchronization
import Testing
@testable import Windlass

extension Tag {
    /// Runs against the local S3 server `Scripts/local-s3.sh` starts, and is skipped without it.
    @Tag static var localS3: Self
}

/// The local S3 server the integration suites run against: `rclone serve s3`, started with
/// `Scripts/local-s3.sh start`. Keep these values in step with that script.
nonisolated enum LocalS3 {
    static let port: UInt16 = 47821
    static let credentials = Credentials(accessKeyID: "windlass-test", secretAccessKey: "windlass-test-secret")

    /// A bucket tests write into, each under its own run prefix.
    static let scratch = "it-alpha"
    /// A second bucket tests write into, for operations that cross buckets.
    static let other = "it-beta"
    /// A bucket with fixed contents (`fixedContents`) that tests only ever read.
    static let fixed = "it-fixed"
    static let fixedContents = ["readme.txt": "readme\n", "docs/one.md": "one\n"]

    /// Whether the server is up. A connect to a closed local port is refused at once, so this
    /// costs nothing when it isn't.
    static let isRunning: Bool = {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socket >= 0 else { return false }
        defer { close(socket) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }()

    /// A connection to the server. Two of them, with different ids, are two sessions — which
    /// is what makes a copy between them take the cross-provider download-and-upload path.
    static func connection(named name: String) -> Connection {
        Connection(name: name, preset: ProviderPreset.known(id: "rcloneServe")!,
                   customHost: "127.0.0.1:\(port)", useTLS: false)
    }
}

/// Keeps test connections' secrets in memory rather than in the user's Keychain.
nonisolated final class MemorySecretStore: SecretStore {
    private let secrets = Mutex<[String: Credentials]>([:])

    func read(account: String) throws -> Credentials? { secrets.withLock { $0[account] } }
    func save(_ credentials: Credentials, account: String) throws { secrets.withLock { $0[account] = credentials } }
    func delete(account: String) throws { _ = secrets.withLock { $0.removeValue(forKey: account) } }
}

/// One test's world against the local server: an `AppEnvironment` of its own holding two
/// connections to it ("A" and "B"), a pasteboard standing in for the drag pasteboard, and a run
/// prefix every key the test touches lives under — so tests can run side by side, and each
/// removes what it wrote.
@MainActor
final class S3Fixture {
    let directory: URL
    let store: ConnectionStore
    let environment: AppEnvironment
    /// Connection "A", where most tests work.
    let primary: Connection
    /// Connection "B": the same server, but a separate session.
    let secondary: Connection
    /// The prefix this test's keys live under, ending in "/".
    let run: String
    /// The browser window operations are started from, where conflict prompts are asked.
    let windowID = UUID()
    /// What drops in this environment read, standing in for the system drag pasteboard.
    let dragPasteboard: NSPasteboard

    var s3: S3Service { environment.s3 }
    var transfers: TransferCoordinator { environment.transfers }

    private init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("WindlassTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = ConnectionStore(fileURL: directory.appendingPathComponent("connections.json"),
                                secrets: MemorySecretStore())
        primary = LocalS3.connection(named: "Local A")
        secondary = LocalS3.connection(named: "Local B")
        try store.add(primary, credentials: LocalS3.credentials)
        try store.add(secondary, credentials: LocalS3.credentials)
        dragPasteboard = NSPasteboard(name: .init("WindlassTests-drag-\(UUID().uuidString)"))
        environment = AppEnvironment(connections: store, dragContext: DragContext(pasteboard: dragPasteboard))
        run = "run-\(UUID().uuidString.prefix(8).lowercased())/"
        transfers.windowOpened(windowID)
    }

    /// Runs `body` in a fresh fixture, then removes everything it wrote and closes its sessions —
    /// also when `body` throws.
    static func with(_ body: (S3Fixture) async throws -> Void) async throws {
        let fixture = try S3Fixture()
        try await fixture.s3.retain(fixture.primary, credentials: LocalS3.credentials)
        do {
            try await body(fixture)
        } catch {
            await fixture.close()
            throw error
        }
        await fixture.close()
    }

    private func close() async {
        await settle()
        for bucket in [LocalS3.scratch, LocalS3.other] {
            if let keys = try? await s3.listAllKeys(connectionID: primary.id, bucket: bucket, prefix: run).keys,
               !keys.isEmpty {
                try? await s3.deleteObjects(connectionID: primary.id, bucket: bucket, keys: Array(keys))
            }
        }
        await transfers.cancelAll()
        await s3.shutdownAll()
        dragPasteboard.releaseGlobally()
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: Locations and items

    /// A folder of this run: `path` "" is the run's own folder, otherwise a path ending in "/".
    func location(_ path: String = "", in bucket: String = LocalS3.scratch,
                  on connection: Connection? = nil) -> S3Location {
        S3Location(connectionID: (connection ?? primary).id, bucket: bucket, prefix: run + path)
    }

    /// The bucket list of a connection.
    func bucketsRoot(on connection: Connection? = nil) -> S3Location {
        S3Location(connectionID: (connection ?? primary).id)
    }

    /// An object of this run, as the browser lists it.
    func object(_ path: String, in bucket: String = LocalS3.scratch, size: Int64? = nil) -> S3Item {
        S3Item(kind: .object, name: (path as NSString).lastPathComponent, key: run + path, bucket: bucket, size: size)
    }

    /// A folder of this run (`path` ends in "/"), as the browser lists it.
    func folder(_ path: String, in bucket: String = LocalS3.scratch) -> S3Item {
        S3Item(kind: .folder, name: (path.dropLast() as NSString).lastPathComponent, key: run + path, bucket: bucket)
    }

    /// A bucket, as the bucket list shows it.
    func bucket(_ name: String) -> S3Item {
        S3Item(kind: .bucket, name: name, key: "", bucket: nil)
    }

    // MARK: Reading and writing the server directly

    /// Writes an object of this run, bypassing the app's operations.
    func put(_ path: String, _ contents: String? = nil, in bucket: String = LocalS3.scratch) async throws {
        let file = directory.appendingPathComponent(UUID().uuidString)
        try Data((contents ?? path).utf8).write(to: file)
        try await s3.upload(connectionID: primary.id, localURL: file, bucket: bucket, key: run + path,
                            headers: ObjectHeaders(forFileNamed: path), onProgress: { _ in })
    }

    /// Every key of this run in `bucket`, relative to the run prefix.
    func keys(in bucket: String = LocalS3.scratch) async throws -> Set<String> {
        let listing = try await s3.listAllKeys(connectionID: primary.id, bucket: bucket, prefix: run)
        return Set(listing.keys.map { String($0.dropFirst(run.count)) })
    }

    /// An object's contents, read back from the server.
    func contents(of path: String, in bucket: String = LocalS3.scratch) async throws -> String {
        let file = directory.appendingPathComponent(UUID().uuidString)
        try await s3.download(connectionID: primary.id, bucket: bucket, key: run + path, to: file, onProgress: { _ in })
        return String(decoding: try Data(contentsOf: file), as: UTF8.self)
    }

    /// A local file or folder tree to upload or drop, under this fixture's directory. `files`
    /// are paths relative to `name`, each written with its own path as its contents.
    func localItem(_ name: String, files: [String] = []) throws -> URL {
        let url = directory.appendingPathComponent("local", isDirectory: true).appendingPathComponent(name)
        if files.isEmpty {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(name.utf8).write(to: url)
        } else {
            for file in files {
                let fileURL = url.appendingPathComponent(file)
                try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try Data(file.utf8).write(to: fileURL)
            }
        }
        return url
    }

    // MARK: Waiting on operations

    /// Waits until no operation is checking, queued, or running.
    ///
    /// An operation stopped at a Replace/Skip prompt has no row while it waits, so this returns
    /// then too; wait for `transfers.pendingConflict` instead to see the prompt.
    @discardableResult
    func settle(timeout: Duration = .seconds(30)) async -> Bool {
        await waitUntil(timeout: timeout) { self.transfers.transfers.allSatisfy(\.isFinished) }
    }

    /// Waits for an operation a drop started to show up, then for it to finish.
    ///
    /// A file drop reads its files after `performDrop` returns, so its first row appears a moment
    /// later — `settle()` alone would find nothing running yet and return at once.
    @discardableResult
    func settleAfterDrop(timeout: Duration = .seconds(30)) async -> Bool {
        guard await waitUntil(timeout: .seconds(5), { !self.transfers.transfers.isEmpty }) else { return false }
        return await settle(timeout: timeout)
    }

    /// The failure messages of every operation that failed.
    var failures: [String] {
        transfers.transfers.compactMap { if case .failed(let message) = $0.state { message } else { nil } }
    }

    /// The rows of operations that download — a download to Downloads, or an export for a drag
    /// to Finder.
    var downloads: [TransferItem] {
        transfers.transfers.filter { $0.direction == .download }
    }
}
