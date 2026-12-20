//
//  Connection.swift
//  Windlass
//

import Foundation

/// A saved connection profile (non-secret). Credentials live in the Keychain,
/// keyed by `keychainAccount`. This is the only persisted model type.
///
/// `nonisolated` so its `Codable` conformance and endpoint helpers are usable
/// from the off-main S3 service layer.
nonisolated struct Connection: Identifiable, Codable, Sendable, Hashable {
    /// Current on-disk schema version for this model. Bump when a change needs
    /// migration logic in `init(from:)`; persisted records carry their own version.
    static let currentSchemaVersion = 1

    /// Schema version this record was written with (defaults to `1` for records
    /// saved before the field existed).
    var schemaVersion: Int = currentSchemaVersion
    var id: UUID
    var name: String
    var preset: ProviderPreset
    /// Region string; meaning depends on the preset (e.g. "auto" for R2,
    /// "us-west-004" for B2). Used for SigV4 signing and some endpoints.
    var region: String?
    /// Cloudflare R2 account id (forms the endpoint host).
    var accountID: String?
    /// Custom/self-hosted host as `host`, `host:port`, or a full URL.
    var customHost: String?
    /// For custom endpoints: use https (true) or http (false).
    var useTLS: Bool
    var addressing: AddressingStyle
    /// Optional bucket to open automatically when the connection is selected.
    var defaultBucket: String?
    /// When non-empty, this is an aggregate connection: each member is a
    /// region/endpoint with its own credentials, and the browser shows the union
    /// of their buckets. Nil/empty for an ordinary single-endpoint connection.
    var members: [ConnectionMember]?

    init(
        id: UUID = UUID(),
        name: String,
        preset: ProviderPreset,
        region: String? = nil,
        accountID: String? = nil,
        customHost: String? = nil,
        useTLS: Bool = true,
        addressing: AddressingStyle? = nil,
        defaultBucket: String? = nil,
        members: [ConnectionMember]? = nil
    ) {
        self.id = id
        self.name = name
        self.preset = preset
        self.region = region ?? preset.defaultRegion
        self.accountID = accountID
        self.customHost = customHost
        self.useTLS = useTLS
        self.addressing = addressing ?? preset.defaultAddressing
        self.defaultBucket = defaultBucket
        self.members = members
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, name, preset, region, accountID, customHost
        case useTLS, addressing, defaultBucket, members
    }

    /// Lenient decode: supplies defaults for fields that didn't exist in older
    /// records so a single missing/renamed key never discards the whole record (and,
    /// combined with `ConnectionStore`'s element-wise decode, never the whole file).
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // `id` and `name` identify the record; if either is truly absent the record
        // is unusable, so let decoding fail for just this element.
        let id = try container.decode(UUID.self, forKey: .id)
        let name = try container.decode(String.self, forKey: .name)
        let preset = try container.decodeIfPresent(ProviderPreset.self, forKey: .preset)
            ?? ProviderPreset.custom
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion)
            ?? 1
        self.id = id
        self.name = name
        self.preset = preset
        self.region = try container.decodeIfPresent(String.self, forKey: .region)
            ?? preset.defaultRegion
        self.accountID = try container.decodeIfPresent(String.self, forKey: .accountID)
        self.customHost = try container.decodeIfPresent(String.self, forKey: .customHost)
        self.useTLS = try container.decodeIfPresent(Bool.self, forKey: .useTLS) ?? true
        self.addressing = try container.decodeIfPresent(AddressingStyle.self, forKey: .addressing)
            ?? preset.defaultAddressing
        self.defaultBucket = try container.decodeIfPresent(String.self, forKey: .defaultBucket)
        self.members = try container.decodeIfPresent([ConnectionMember].self, forKey: .members)
    }

    /// Whether the connection references a provider id that is no longer in the
    /// catalog. Such connections keep their original id but can't derive endpoints
    /// reliably, so they are neither resolvable nor equivalent to `.custom`.
    var hasUnknownProvider: Bool { !preset.isKnown }

    /// True when this connection fans out across multiple region members.
    var isAggregate: Bool { members?.isEmpty == false }

    /// The endpoint to give Soto, or `nil` to let Soto derive it (AWS).
    var resolvedEndpoint: String? {
        preset.endpoint(region: region, accountID: accountID, customHost: customHost, useTLS: useTLS)
    }

    /// A non-empty region for SigV4 signing. Soto requires *some* region even
    /// when the provider ignores it. Some providers (Synology C2) sign with a
    /// fixed region regardless of which location endpoint is in use.
    var signingRegion: String {
        if let fixed = preset.fixedSigningRegion { return fixed }
        if let region, !region.trimmed.isEmpty { return region.trimmed }
        return preset.defaultRegion ?? "us-east-1"
    }

    /// Keychain account identifier for this connection's credentials.
    var keychainAccount: String { id.uuidString }

    /// Whether the profile has enough information to build an S3 client.
    var isResolvable: Bool {
        switch preset.endpointRule {
        case .awsManaged: return true
        case .account: return accountID?.trimmed.isEmpty == false
        case .region: return region?.trimmed.isEmpty == false
        case .userEndpoint: return customHost?.trimmed.isEmpty == false
        }
    }
}
