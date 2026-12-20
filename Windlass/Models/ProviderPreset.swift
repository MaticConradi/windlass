//
//  ProviderPreset.swift
//  Windlass
//

import Foundation

/// A known S3-compatible provider and the rules for deriving a Soto endpoint,
/// region, and addressing style from the fields a user supplies.
///
/// This is the single source of truth for provider quirks. Rather than a giant
/// switch per quirk, each provider is one entry in the `all` catalog, classified
/// by an `EndpointRule` (how the endpoint is formed) and a `RegionMode` (how the
/// region is presented in the editor). The `custom` entry — and any provider
/// whose endpoint the user must paste — uses `.userEndpoint`.
///
/// `nonisolated` so its helpers and `Codable` conformance are usable from the
/// off-main S3 service layer. The value persisted in a `Connection` is just `id`.
nonisolated struct ProviderPreset: Identifiable, Sendable, Hashable, Codable {
    /// How the Soto endpoint URL is formed for this provider.
    enum EndpointRule: Sendable, Hashable {
        /// Soto derives `s3.<region>.amazonaws.com` itself (AWS only).
        case awsManaged
        /// A full URL templated on the account ID, e.g.
        /// `https://{account}.r2.cloudflarestorage.com`.
        case account(String)
        /// A full URL templated on the region/location, e.g.
        /// `https://s3.{region}.wasabisys.com`.
        case region(String)
        /// The user pastes the endpoint host (per-account/self-hosted providers).
        case userEndpoint
    }

    /// How the region row is presented in the connection editor.
    enum RegionMode: Sendable, Hashable {
        /// Detected per bucket and cached (multi-region accounts: AWS/Wasabi/B2).
        case perBucketAuto
        /// A picker seeded from `regions`, free text still allowed.
        case picker
        /// A fixed, read-only value (e.g. R2's "auto").
        case fixed
        /// A free-text field, no suggestions (self-hosted / unknown gateways).
        case editable
        /// Hidden; the (account-specific) endpoint implies the region (IDrive e2).
        case impliedByEndpoint
    }

    let id: String
    let displayName: String
    let symbolName: String
    let endpointRule: EndpointRule
    let regionMode: RegionMode
    /// Suggested regions for the picker (empty for `.editable`/host-only providers).
    let regions: [RegionInfo]
    /// Starting region, or `nil` when the user must choose (e.g. Backblaze).
    let defaultRegion: String?
    /// A SigV4 region that overrides the user's region/location choice. Synology
    /// C2 signs as `us-east-1` regardless of which location endpoint is used.
    let fixedSigningRegion: String?
    let defaultAddressing: AddressingStyle
    /// Providers where one account spans regions reachable only via their own
    /// regional endpoint, so each bucket needs region resolution.
    let supportsPerBucketRegion: Bool
    /// Providers where access keys are bound to one region/endpoint, so a user may
    /// opt into an aggregate connection holding several (endpoint + key) members.
    let supportsAggregate: Bool
    /// Placeholder for the host field (`.userEndpoint` providers).
    let hostPrompt: String
    /// Short hint shown under the host field (where to find the endpoint/keys).
    let docHint: String?
    /// `false` for a placeholder preset synthesized when a persisted connection
    /// names a provider id that is no longer in the catalog (renamed/removed). The
    /// original id is preserved so the connection round-trips and can recover if the
    /// provider returns; the UI surfaces a banner instead of silently repointing it.
    let isKnown: Bool

    init(
        id: String,
        displayName: String,
        symbolName: String = "cloud",
        endpointRule: EndpointRule,
        regionMode: RegionMode,
        regions: [RegionInfo] = [],
        defaultRegion: String? = nil,
        fixedSigningRegion: String? = nil,
        defaultAddressing: AddressingStyle = .virtualHosted,
        supportsPerBucketRegion: Bool = false,
        supportsAggregate: Bool = false,
        hostPrompt: String = "host or https://endpoint",
        docHint: String? = nil,
        isKnown: Bool = true
    ) {
        self.id = id
        self.displayName = displayName
        self.symbolName = symbolName
        self.endpointRule = endpointRule
        self.regionMode = regionMode
        self.regions = regions
        self.defaultRegion = defaultRegion
        self.fixedSigningRegion = fixedSigningRegion
        self.defaultAddressing = defaultAddressing
        self.supportsPerBucketRegion = supportsPerBucketRegion
        self.supportsAggregate = supportsAggregate
        self.hostPrompt = hostPrompt
        self.docHint = docHint
        self.isKnown = isKnown
    }

    // MARK: Field requirements (drive the connection editor's visible fields)

    var requiresAccountID: Bool {
        if case .account = endpointRule { return true }
        return false
    }

    /// Providers needing a user-entered endpoint host.
    var requiresCustomHost: Bool { endpointRule == .userEndpoint }

    /// Whether the editor exposes the HTTPS toggle and addressing-style picker —
    /// only for host-it-yourself / paste-the-endpoint providers, where the right
    /// values can't be assumed.
    var allowsTransportOptions: Bool { requiresCustomHost }

    /// Label for the host/endpoint field.
    var hostFieldTitle: String { regionMode == .impliedByEndpoint ? "Endpoint" : "Host" }

    // MARK: Soto behaviour

    /// Every provider but AWS gets the newer `x-amz-checksum-*` / `aws-chunked`
    /// trailers turned off: they're optional, and a number of S3-compatible
    /// gateways reject them outright. AWS keeps them (integrity verification).
    var disablesAdditionalChecksums: Bool { endpointRule != .awsManaged }

    /// Paste-the-endpoint providers also skip the `Expect: 100-continue`
    /// handshake, which some gateways mishandle.
    var disables100Continue: Bool { requiresCustomHost }

    /// Display info for a region code within this provider's catalog, if known.
    func regionInfo(forCode code: String) -> RegionInfo? {
        regions.first { $0.code == code }
    }

    // MARK: Endpoint derivation

    /// The endpoint string to hand to Soto, or `nil` when Soto should derive it
    /// from the region (AWS) or a required field is missing.
    func endpoint(region: String?, accountID: String?, customHost: String?, useTLS: Bool) -> String? {
        switch endpointRule {
        case .awsManaged:
            return nil // Soto derives s3.<region>.amazonaws.com and signs accordingly.
        case .account(let format):
            guard let accountID = accountID?.trimmed, !accountID.isEmpty else { return nil }
            return format.replacingOccurrences(of: "{account}", with: accountID)
        case .region(let format):
            guard let region = region?.trimmed, !region.isEmpty else { return nil }
            return format.replacingOccurrences(of: "{region}", with: region)
        case .userEndpoint:
            guard let host = customHost?.trimmed, !host.isEmpty else { return nil }
            // An explicitly pasted scheme wins (a local `http://` MinIO is deliberate);
            // otherwise derive the scheme from the HTTPS toggle.
            let endpoint = host.contains("://") ? host : "\(useTLS ? "https" : "http")://\(host)"
            // Reject a malformed paste rather than handing Soto a broken endpoint.
            guard let components = URLComponents(string: endpoint),
                  components.host?.isEmpty == false else { return nil }
            return endpoint
        }
    }
}

// MARK: - Identity & persistence

// Identity is the stable `id`; the rest of a preset is catalog-derived data.
nonisolated extension ProviderPreset {
    static func == (lhs: ProviderPreset, rhs: ProviderPreset) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

// A connection persists only the provider `id`; everything else is looked up.
nonisolated extension ProviderPreset {
    init(from decoder: Decoder) throws {
        let id = try decoder.singleValueContainer().decode(String.self)
        self = ProviderPreset.resolved(id: id)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(id)
    }
}