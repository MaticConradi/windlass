//
//  SecretStore.swift
//  Windlass
//

import Foundation

/// Where connection secrets are kept, one per account (a connection or aggregate member id).
///
/// The app keeps them in the login Keychain. The seam exists so tests can give throwaway
/// connections their secrets in memory instead of writing them into the user's Keychain.
nonisolated protocol SecretStore: Sendable {
    /// The secret saved for `account`, or `nil` when there is none.
    /// - Throws: When the store can't be read, as distinct from holding nothing.
    func read(account: String) throws -> Credentials?

    /// Saves `credentials` for `account`, replacing any secret already there.
    func save(_ credentials: Credentials, account: String) throws

    /// Removes the secret for `account`. Removing one that isn't there succeeds.
    func delete(account: String) throws
}

/// The app's secret store: the login Keychain (see `KeychainStore`).
nonisolated struct KeychainSecretStore: SecretStore {
    func read(account: String) throws -> Credentials? {
        try KeychainStore.read(account: account)
    }

    func save(_ credentials: Credentials, account: String) throws {
        try KeychainStore.save(credentials, account: account)
    }

    func delete(account: String) throws {
        try KeychainStore.delete(account: account)
    }
}
