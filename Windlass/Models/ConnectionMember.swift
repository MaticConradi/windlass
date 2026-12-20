//
//  ConnectionMember.swift
//  Windlass
//

import Foundation

/// One region/endpoint of an aggregate connection. Carries the per-region
/// endpoint fields (the parent `Connection` owns the shared `preset` and
/// `addressing`); the member's credentials live in the Keychain keyed by its id.
///
/// Providers like IDrive e2 bind each access key to a single region endpoint, so
/// an aggregate connection holds several members and presents their buckets as one.
nonisolated struct ConnectionMember: Identifiable, Codable, Sendable, Hashable {
    var id: UUID
    var region: String?
    var accountID: String?
    var customHost: String?
    var useTLS: Bool

    init(
        id: UUID = UUID(),
        region: String? = nil,
        accountID: String? = nil,
        customHost: String? = nil,
        useTLS: Bool = true
    ) {
        self.id = id
        self.region = region
        self.accountID = accountID
        self.customHost = customHost
        self.useTLS = useTLS
    }

    /// Keychain account identifier for this member's credentials.
    var keychainAccount: String { id.uuidString }

    /// A human label for the member, derived from its endpoint (no manual entry): the
    /// region code for region-templated providers, or the region segment of the pasted host
    /// for endpoint providers (IDrive e2: `<id>.<region>.idrivee2-…`).
    /// - Parameter parent: The connection this member belongs to, for its provider rule.
    /// - Returns: The label, or `nil` when no region or host is set to derive one from.
    func displayLabel(parent: Connection) -> String? {
        switch parent.preset.endpointRule {
        case .userEndpoint:
            if let host = customHost?.trimmed, !host.isEmpty {
                return Self.regionLabel(fromHost: host)
            }
        case .region, .account, .awsManaged:
            if let region = region?.trimmed, !region.isEmpty {
                return region
            }
        }
        return nil
    }

    /// Extracts a readable region token from a pasted endpoint host. IDrive e2
    /// endpoints look like `<id>.<region>.idrivee2-<n>.com`, so the second label is
    /// the region (e.g. "da", "va"); otherwise fall back to the bare host.
    static func regionLabel(fromHost host: String) -> String {
        var value = host
        if let scheme = value.range(of: "://") { value = String(value[scheme.upperBound...]) }
        value = value.split(separator: "/").first.map(String.init) ?? value
        let parts = value.split(separator: ".")
        if parts.count >= 3, value.lowercased().contains("idrivee2") {
            return parts[1].uppercased()
        }
        return value
    }

    /// A standalone `Connection` for this member, reusing the parent's provider
    /// and addressing. Fed to the existing `S3ServiceFactory` / `BucketRegionProbe`
    /// so aggregate members build clients through the same path as everything else.
    func asConnection(parent: Connection) -> Connection {
        let label = displayLabel(parent: parent)
        return Connection(
            id: id,
            name: label.map { "\(parent.name) · \($0)" } ?? parent.name,
            preset: parent.preset,
            region: region,
            accountID: accountID,
            customHost: customHost,
            useTLS: useTLS,
            addressing: parent.addressing
        )
    }

    /// Whether the member has the endpoint fields its provider needs.
    func isResolvable(parent: Connection) -> Bool {
        asConnection(parent: parent).isResolvable
    }
}
