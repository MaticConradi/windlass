//
//  CredentialSync.swift
//  Windlass
//

import Foundation
import OSLog

/// Bridges connections and their aggregate members to their Keychain secrets: reads (with
/// logging), deletes, and the write-then-clean-up dance that keeps the Keychain consistent
/// with a connection save. Isolating this keeps the Keychain-consistency rules apart from
/// `ConnectionStore`'s JSON persistence.
nonisolated struct CredentialSync {
    private let logger = Logger(category: "ConnectionStore")
    /// Where the secrets live: the login Keychain, unless a test supplies its own store.
    private let secrets: any SecretStore

    init(secrets: any SecretStore = KeychainSecretStore()) {
        self.secrets = secrets
    }

    /// The stored secret for a Keychain account.
    /// - Parameter account: The Keychain account to read.
    /// - Returns: The credentials, or `nil` if none are saved.
    /// - Throws: A `KeychainError` when the read itself fails (as distinct from there being
    ///   no item).
    func credentials(account: String) throws -> Credentials? {
        try secrets.read(account: account)
    }

    /// The stored secret for a Keychain account, logging (rather than throwing) a read failure.
    /// - Parameter account: The Keychain account to read.
    /// - Returns: The credentials, or `nil` when none are saved or the read failed.
    func stored(account: String) -> Credentials? {
        do {
            return try credentials(account: account)
        } catch {
            logger.error("Failed to read credentials for \(account, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Deletes the Keychain secret for an account, logging (rather than throwing) a failure.
    /// `SecretStore.delete` treats "not found" as success, so any thrown error is genuine.
    /// - Parameter account: The Keychain account to delete.
    func delete(account: String) {
        do {
            try secrets.delete(account: account)
        } catch {
            logger.error("Failed to delete Keychain item \(account, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Writes the Keychain items a save needs and deletes ones it obsoletes (members dropped
    /// since `previous`, or the connection-level item once a connection becomes aggregate).
    /// - Parameters:
    ///   - connection: The connection being saved.
    ///   - credentials: The standard connection's secret, or `nil` to leave it untouched.
    ///   - memberCredentials: Each aggregate member's secret, keyed by member id.
    ///   - previous: The connection's prior persisted state, if any.
    /// - Throws: A `KeychainError` when a secret can't be written; newly-written secrets are
    ///   rolled back and any removed connection-level secret restored first, so a partial
    ///   failure never strands a secret or wipes a pre-existing one.
    func apply(
        for connection: Connection,
        credentials: Credentials?,
        memberCredentials: [UUID: Credentials],
        previous: Connection?
    ) throws {
        // Accounts that already had a secret before this call — safe to leave intact on
        // rollback. Only accounts *newly* created here are rolled back on a partial failure,
        // so a mid-loop error can't strand a secret with no owning (never persisted)
        // connection, and a failed update can't wipe a pre-existing secret.
        var previousAccounts = Set((previous?.members ?? []).map(\.keychainAccount))
        if let previous { previousAccounts.insert(previous.keychainAccount) }

        var written: [String] = []
        // The connection-level secret an aggregate save removes up front, captured so a
        // failure partway through the member writes can put it back — otherwise a connection
        // reverted from aggregate to standard would find its original secret already gone.
        var removedConnectionSecret: Credentials?
        do {
            if connection.isAggregate {
                // The connection-level item is unused for aggregate connections.
                removedConnectionSecret = stored(account: connection.keychainAccount)
                delete(account: connection.keychainAccount)
                for member in connection.members ?? [] {
                    if let creds = memberCredentials[member.id] {
                        try secrets.save(creds, account: member.keychainAccount)
                        written.append(member.keychainAccount)
                    }
                }
            } else if let credentials {
                try secrets.save(credentials, account: connection.keychainAccount)
                written.append(connection.keychainAccount)
            }
        } catch {
            for account in written where !previousAccounts.contains(account) {
                try? secrets.delete(account: account)
            }
            if let removedConnectionSecret {
                try? secrets.save(removedConnectionSecret, account: connection.keychainAccount)
            }
            throw error
        }

        // Delete Keychain items for members that no longer exist.
        let currentMemberIDs = Set((connection.members ?? []).map(\.id))
        for member in previous?.members ?? [] where !currentMemberIDs.contains(member.id) {
            delete(account: member.keychainAccount)
        }
    }
}
