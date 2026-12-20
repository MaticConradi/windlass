//
//  KeychainStore.swift
//  Windlass
//

import Foundation
import Security

/// A failure reading or writing a Keychain item.
nonisolated enum KeychainError: Error, LocalizedError, Sendable {
    /// The stored item was found but its contents weren't in the expected format.
    case unexpectedData
    /// The Keychain returned an unrecognized status code.
    case unhandled(OSStatus)

    var errorDescription: String? {
        switch self {
        case .unexpectedData:
            return "The Keychain returned data in an unexpected format."
        case .unhandled(let status):
            let message = SecCopyErrorMessageString(status, nil) as String?
            return "Keychain error: \(message ?? "OSStatus \(status)")"
        }
    }
}

/// Stores per-connection `Credentials` as a generic-password Keychain item.
///
/// Stateless and `nonisolated` so the off-main service layer can read secrets
/// without hopping to the main actor. One item per connection, keyed by the
/// connection's UUID string under a single service name.
nonisolated enum KeychainStore {
    static let service = "\(AppIdentity.identifier).credentials"

    /// Protection class for stored secrets: readable only while the device is
    /// unlocked, never synced to iCloud Keychain, never included in backups.
    /// Computed (not stored) so the non-`Sendable` `CFString` isn't a mutable global.
    ///
    /// The file keychain ignores this attribute — it only takes effect in the
    /// data-protection keychain, which a sandboxed app can't reach without an
    /// `application-identifier` entitlement (see `baseQuery`). Set anyway so the
    /// protection class is already right if the app ever gains that entitlement.
    static var accessible: CFString { kSecAttrAccessibleWhenUnlockedThisDeviceOnly }

    /// Base query identifying a single credential item.
    ///
    /// Deliberately does *not* pass `kSecUseDataProtectionKeychain`. This app is
    /// sandboxed but signed without an `application-identifier` entitlement, so opting
    /// into the data-protection keychain makes every read miss and every write fail with
    /// `errSecMissingEntitlement`. Items therefore live in the login (file) keychain.
    /// - Parameter account: The Keychain account key (a connection or member id).
    /// - Returns: The query dictionary identifying that item.
    private static func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    /// Stores credentials for an account, replacing any existing item.
    /// - Parameters:
    ///   - credentials: The secret material to store.
    ///   - account: The Keychain account key (a connection or member id).
    /// - Throws: `KeychainError.unhandled` when the Keychain rejects the write.
    static func save(_ credentials: Credentials, account: String) throws {
        let data = try JSONEncoder().encode(credentials)
        let match = baseQuery(account: account)

        // Upsert: try update first, then add if missing. The accessibility class is
        // reasserted on update as well as add, so both paths agree on it.
        let updateStatus = SecItemUpdate(
            match as CFDictionary,
            [
                kSecValueData as String: data,
                kSecAttrAccessible as String: accessible,
            ] as CFDictionary
        )

        switch updateStatus {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var newItem = match
            newItem[kSecValueData as String] = data
            newItem[kSecAttrAccessible as String] = accessible
            let addStatus = SecItemAdd(newItem as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError.unhandled(addStatus) }
        default:
            throw KeychainError.unhandled(updateStatus)
        }
    }

    /// Reads the credentials stored for an account.
    /// - Parameter account: The Keychain account key (a connection or member id).
    /// - Returns: The stored credentials, or `nil` if no item exists.
    /// - Throws: `KeychainError.unexpectedData` when the item holds no data, a `DecodingError`
    ///   when its data isn't stored credentials, or `.unhandled` when the Keychain read fails.
    static func read(account: String) throws -> Credentials? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)

        switch status {
        case errSecSuccess:
            guard let data = item as? Data else { throw KeychainError.unexpectedData }
            return try JSONDecoder().decode(Credentials.self, from: data)
        case errSecItemNotFound:
            return nil
        default:
            throw KeychainError.unhandled(status)
        }
    }

    /// Removes the credentials stored for an account. A missing item is treated as
    /// success, so deletion is idempotent.
    /// - Parameter account: The Keychain account key (a connection or member id).
    static func delete(account: String) throws {
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unhandled(status)
        }
    }
}
