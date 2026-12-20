//
//  Credentials.swift
//  Windlass
//

import Foundation

/// The secret material for a connection. Persisted only in the Keychain,
/// never written to the connections JSON.
///
/// `nonisolated` so its `Codable` conformance can be used by the off-main
/// `KeychainStore` (under the project's default `MainActor` isolation, an
/// unannotated type's conformances would be main-actor-isolated).
nonisolated struct Credentials: Codable, Sendable, Hashable {
    var accessKeyID: String
    var secretAccessKey: String
    /// Optional temporary-credentials token (STS / federated access).
    var sessionToken: String?

    init(accessKeyID: String, secretAccessKey: String, sessionToken: String? = nil) {
        self.accessKeyID = accessKeyID
        self.secretAccessKey = secretAccessKey
        self.sessionToken = (sessionToken?.isEmpty == true) ? nil : sessionToken
    }

    private enum CodingKeys: String, CodingKey {
        case accessKeyID, secretAccessKey, sessionToken
    }

    /// Route decoding through the memberwise init so a persisted empty `sessionToken`
    /// normalizes to `nil` (matching freshly-constructed values for `Equatable`/`nil`
    /// checks) instead of round-tripping as `""`.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            accessKeyID: try container.decode(String.self, forKey: .accessKeyID),
            secretAccessKey: try container.decode(String.self, forKey: .secretAccessKey),
            sessionToken: try container.decodeIfPresent(String.self, forKey: .sessionToken)
        )
    }

    /// Blank credentials: the starting point for a form the user hasn't filled in yet.
    static let empty = Credentials(accessKeyID: "", secretAccessKey: "")

    var isComplete: Bool {
        !accessKeyID.trimmed.isEmpty && !secretAccessKey.trimmed.isEmpty
    }

    /// A copy of these credentials with `accessKeyID`, `secretAccessKey`, and
    /// `sessionToken` whitespace-trimmed. Matches the normalization applied before
    /// signing, so a pasted trailing newline can't reach the Keychain or the request
    /// signer (where it would surface as `SignatureDoesNotMatch`).
    var trimmed: Credentials {
        Credentials(accessKeyID: accessKeyID.trimmed,
                    secretAccessKey: secretAccessKey.trimmed,
                    sessionToken: sessionToken?.trimmed)
    }
}
