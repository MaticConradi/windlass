//
//  AddressingStyle.swift
//  Windlass
//

import Foundation

/// How bucket names are placed in request URLs.
///
/// - `virtualHosted`: `https://bucket.endpoint/key` (AWS default, most managed providers).
/// - `path`: `https://endpoint/bucket/key` (required for MinIO, raw-IP, and many
///   self-hosted gateways that can't resolve a bucket subdomain).
nonisolated enum AddressingStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    case virtualHosted
    case path

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .virtualHosted: "Virtual-hosted (bucket.endpoint)"
        case .path: "Path-style (endpoint/bucket)"
        }
    }
}
