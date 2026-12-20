//
//  ConnectionStore.swift
//  Windlass
//

import Foundation
import Observation
import OSLog

/// Owns the list of saved connections. Profile metadata is persisted as JSON in
/// Application Support; secrets are delegated to the Keychain. Main-actor isolated
/// (the project default) since it is observed directly by the UI.
@Observable
final class ConnectionStore {
    private(set) var connections: [Connection] = []

    private let fileURL: URL
    private let logger = Logger(category: "ConnectionStore")
    /// Owns every Keychain read/write/delete for connections and their members, keeping the
    /// Keychain-consistency rules out of this store's JSON persistence.
    private let credentialSync: CredentialSync

    /// Set when the on-disk file exists but couldn't be decoded as an array at all
    /// (corrupt/foreign JSON), or Application Support couldn't be resolved. While true,
    /// `persist()` refuses to write so a load failure can never overwrite a file that may
    /// still hold recoverable data — meaning connection edits won't survive a relaunch. The
    /// UI observes this to warn the user rather than let saves fail silently.
    private(set) var persistDisabled = false

    /// - Parameters:
    ///   - fileURL: Where the connections are saved; the app's Application Support file when `nil`.
    ///   - secrets: Where their secrets are kept: the login Keychain, unless a test supplies a
    ///     store of its own.
    init(fileURL: URL? = nil, secrets: any SecretStore = KeychainSecretStore()) {
        credentialSync = CredentialSync(secrets: secrets)
        if let fileURL {
            self.fileURL = fileURL
        } else if let resolved = Self.defaultFileURL() {
            self.fileURL = resolved
        } else {
            // Application Support couldn't be resolved. Point at a temp path but disable
            // persistence, so connections are never silently written somewhere the OS
            // may purge between launches — an explicit failure beats quiet data loss.
            self.fileURL = Self.fileURL(in: FileManager.default.temporaryDirectory)
            persistDisabled = true
            logger.error("Application Support unavailable; connection changes will not be saved this session.")
        }
        load()
    }

    private static func defaultFileURL() -> URL? {
        guard let base = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else { return nil }
        return fileURL(in: base)
    }

    /// Where `connections.json` lives under a base directory.
    private static func fileURL(in base: URL) -> URL {
        base
            .appendingPathComponent(AppIdentity.identifier, isDirectory: true)
            .appendingPathComponent("connections.json", isDirectory: false)
    }

    // MARK: Loading / saving

    /// Loads the saved connections from disk. Decodes record-by-record so one
    /// unreadable entry doesn't discard the rest, and backs the file up whenever a
    /// record is dropped or the whole file fails to decode.
    func load() {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch CocoaError.fileReadNoSuchFile {
            connections = []   // no file yet — first launch
            return
        } catch {
            // The file exists but couldn't be read (permissions, I/O). Treated like a corrupt
            // file rather than a missing one: the next save would otherwise replace every
            // connection it holds with whatever was added this session.
            logger.error("Failed to read connections.json: \(error.localizedDescription, privacy: .public)")
            connections = []
            persistDisabled = true
            return
        }
        do {
            // Decode element-by-element so one bad/old record (e.g. a renamed field)
            // doesn't discard every other connection the way an atomic array decode
            // would. `Connection.init(from:)` already backfills missing fields.
            let decoded = try JSONDecoder().decode([FailableDecodable<Connection>].self, from: data)
            let survivors = decoded.compactMap(\.value)
            connections = survivors
            if survivors.count != decoded.count {
                // Some records were unreadable and dropped. Preserve the original file
                // so nothing is lost when we next persist the (smaller) survivor set.
                let dropped = decoded.count - survivors.count
                logger.error("Dropped \(dropped, privacy: .public) unreadable connection record(s); backing up connections.json")
                backUpCorruptFile(data)
            }
        } catch {
            // The file isn't even a JSON array (corrupt/foreign). Keep the in-memory
            // list empty but refuse to persist over the file, so a load failure can't
            // wipe data that may still be recoverable. Back it up for the user.
            logger.error("Failed to decode connections.json: \(error.localizedDescription, privacy: .public)")
            persistDisabled = true
            backUpCorruptFile(data)
        }
    }

    /// Copies the current on-disk file to a timestamped `connections.json.<epoch>.bak`
    /// (best effort) so a degraded or failed load never silently loses the original
    /// bytes. The per-call timestamp keeps a later failure from overwriting an earlier
    /// backup.
    /// - Parameter data: The raw file bytes to preserve.
    private func backUpCorruptFile(_ data: Data) {
        let stamp = Int(Date().timeIntervalSince1970)
        let backupURL = fileURL.appendingPathExtension("\(stamp).bak")
        do {
            try data.write(to: backupURL, options: .atomic)
        } catch {
            logger.error("Failed to back up connections.json: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func persist() {
        guard !persistDisabled else {
            logger.error("Refusing to persist: the existing connections.json could not be read and may hold recoverable data.")
            return
        }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(connections)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Non-fatal: the in-memory list stays usable for this session.
            logger.error("Failed to persist connections.json: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Mutations (keep Keychain + JSON in sync)

    /// Adds a connection, writing its credentials to the Keychain before appending it
    /// to the persisted list.
    /// - Parameters:
    ///   - connection: The connection to add.
    ///   - credentials: The secret for a standard connection; ignored for aggregates.
    ///   - memberCredentials: Each aggregate member's secret, keyed by member id.
    /// - Throws: A `KeychainError` when a secret can't be written; the connection is not
    ///   added in that case.
    func add(
        _ connection: Connection,
        credentials: Credentials? = nil,
        memberCredentials: [UUID: Credentials] = [:]
    ) throws {
        try credentialSync.apply(for: connection, credentials: credentials,
                                 memberCredentials: memberCredentials, previous: nil)
        connections.append(connection)
        persist()
    }

    /// Updates a connection's metadata and credentials. For non-aggregate
    /// connections `credentials` is saved (nil leaves the stored secret untouched);
    /// for aggregate connections each member's credentials come via
    /// `memberCredentials`. Keychain items for removed members are cleaned up.
    /// - Parameters:
    ///   - connection: The connection to update (matched by id).
    ///   - credentials: The standard connection's new secret, or `nil` to leave it as-is.
    ///   - memberCredentials: Each aggregate member's secret, keyed by member id.
    /// - Throws: A `KeychainError` when a secret can't be written; a partial failure is
    ///   rolled back so a pre-existing secret is never left wiped.
    func update(
        _ connection: Connection,
        credentials: Credentials?,
        memberCredentials: [UUID: Credentials] = [:]
    ) throws {
        let index = connections.firstIndex { $0.id == connection.id }
        try credentialSync.apply(for: connection, credentials: credentials,
                                 memberCredentials: memberCredentials, previous: index.map { connections[$0] })
        if let index {
            connections[index] = connection
        } else {
            connections.append(connection)
        }
        persist()
    }

    /// Removes a connection and deletes its Keychain secrets (connection-level plus
    /// every member's).
    /// - Parameter connection: The connection to remove.
    func remove(_ connection: Connection) {
        // Deletion is best-effort (`CredentialSync.delete` logs rather than throws): removal
        // proceeds even if a secret can't be cleared, leaving at worst an orphaned secret.
        credentialSync.delete(account: connection.keychainAccount)
        for member in connection.members ?? [] {
            credentialSync.delete(account: member.keychainAccount)
        }
        connections.removeAll { $0.id == connection.id }
        persist()
    }

    /// The connection with the given id, or `nil` if none is stored.
    /// - Parameter id: The connection id to look up.
    /// - Returns: The matching connection, or `nil`.
    func connection(withID id: UUID) -> Connection? {
        connections.first { $0.id == id }
    }

    /// The stored secret for a standard connection, logging (rather than throwing) a read
    /// failure. Use this where a missing secret and a failed read are handled the same way;
    /// prefer `credentialSet(for:)` where the distinction matters.
    /// - Parameter connection: The connection whose secret to read.
    /// - Returns: The credentials, or `nil` when none are saved or the read failed.
    func storedCredentials(for connection: Connection) -> Credentials? {
        credentialSync.stored(account: connection.keychainAccount)
    }

    /// The stored secret for one member of an aggregate connection, logging (rather than
    /// throwing) a read failure.
    /// - Parameter member: The member whose secret to read.
    /// - Returns: The credentials, or `nil` when none are saved or the read failed.
    func storedCredentials(forMember member: ConnectionMember) -> Credentials? {
        credentialSync.stored(account: member.keychainAccount)
    }

    /// The session ticket to open for a location or item: the concrete connection plus its
    /// stored credentials. For an aggregate connection a bucket is owned by a member, so that
    /// member's standalone connection and its own secret are used; otherwise the connection's own.
    /// - Parameters:
    ///   - connectionID: The connection to resolve.
    ///   - memberID: The owning member for an aggregate connection, if any.
    /// - Returns: The ticket, or `nil` when the connection is unknown or its secret is missing.
    func sessionTicket(connectionID: UUID, memberID: UUID?) -> SessionTicket? {
        guard let parent = connection(withID: connectionID) else { return nil }
        if let memberID, let member = parent.members?.first(where: { $0.id == memberID }) {
            guard let credentials = storedCredentials(forMember: member) else { return nil }
            return SessionTicket(connection: member.asConnection(parent: parent), credentials: credentials)
        }
        guard let credentials = storedCredentials(for: parent) else { return nil }
        return SessionTicket(connection: parent, credentials: credentials)
    }

    /// The stored credentials needed to open `connection`: the single secret for a
    /// standard connection, or every member's secret for an aggregate one.
    /// - Parameter connection: The connection to read secrets for.
    /// - Returns: `single` — the standard connection's credentials (`nil` for an
    ///   aggregate, or when none are stored); `members` — each aggregate member's
    ///   credentials keyed by member id (empty for a standard connection).
    /// - Throws: A `KeychainError` when a Keychain read itself fails (as distinct from there
    ///   being no item).
    func credentialSet(for connection: Connection) throws -> (single: Credentials?, members: [UUID: Credentials]) {
        guard connection.isAggregate else {
            return (try credentialSync.credentials(account: connection.keychainAccount), [:])
        }
        var members: [UUID: Credentials] = [:]
        for member in connection.members ?? [] {
            if let creds = try credentialSync.credentials(account: member.keychainAccount) {
                members[member.id] = creds
            }
        }
        return (nil, members)
    }

    /// Adds a copy of `connection` (named "… copy") with freshly generated ids, carrying its
    /// stored credentials across to the copy.
    ///
    /// Copies the value and replaces only its identity, so any field added to `Connection`
    /// later is duplicated too rather than silently reset to its default.
    /// - Parameter connection: The connection to duplicate.
    func duplicate(_ connection: Connection) throws {
        var copy = connection
        copy.id = UUID()
        copy.name = connection.name + " copy"
        // Secrets are passed through only where they read back. Writing a blank one would
        // persist a real, empty Keychain item that then fails signing as
        // `SignatureDoesNotMatch` — worse than leaving the copy prompting for a key.
        if connection.isAggregate {
            // Each member gets a fresh id so its Keychain item doesn't alias the original's.
            var memberCredentials: [UUID: Credentials] = [:]
            copy.members = connection.members?.map { member in
                var memberCopy = member
                memberCopy.id = UUID()
                memberCredentials[memberCopy.id] = storedCredentials(forMember: member)
                return memberCopy
            }
            try add(copy, memberCredentials: memberCredentials)
        } else {
            try add(copy, credentials: storedCredentials(for: connection))
        }
    }
}
