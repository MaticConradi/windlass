//
//  RegionInfo.swift
//  Windlass
//

import Foundation

/// A selectable region with human-readable location info, used to make the
/// region picker friendlier. The underlying value sent to S3 is `code`.
nonisolated struct RegionInfo: Sendable, Hashable, Identifiable {
    let code: String
    let city: String
    let continent: String

    var id: String { code }

    /// e.g. "us-east-1 — N. Virginia".
    var label: String { "\(code) — \(city)" }
    /// e.g. "N. Virginia · North America".
    var locationDescription: String { "\(city) · \(continent)" }
}

nonisolated extension RegionInfo {
    /// Continent grouping order for menus.
    static let continentOrder = [
        "North America", "South America", "Europe",
        "Africa", "Middle East", "Asia Pacific", "Global",
    ]

    static let aws: [RegionInfo] = [
        .init(code: "us-east-1", city: "N. Virginia", continent: "North America"),
        .init(code: "us-east-2", city: "Ohio", continent: "North America"),
        .init(code: "us-west-1", city: "N. California", continent: "North America"),
        .init(code: "us-west-2", city: "Oregon", continent: "North America"),
        .init(code: "ca-central-1", city: "Canada (Central)", continent: "North America"),
        .init(code: "ca-west-1", city: "Calgary", continent: "North America"),
        .init(code: "mx-central-1", city: "Mexico (Central)", continent: "North America"),
        .init(code: "sa-east-1", city: "São Paulo", continent: "South America"),
        .init(code: "eu-west-1", city: "Ireland", continent: "Europe"),
        .init(code: "eu-west-2", city: "London", continent: "Europe"),
        .init(code: "eu-west-3", city: "Paris", continent: "Europe"),
        .init(code: "eu-central-1", city: "Frankfurt", continent: "Europe"),
        .init(code: "eu-central-2", city: "Zurich", continent: "Europe"),
        .init(code: "eu-south-1", city: "Milan", continent: "Europe"),
        .init(code: "eu-south-2", city: "Spain", continent: "Europe"),
        .init(code: "eu-north-1", city: "Stockholm", continent: "Europe"),
        .init(code: "af-south-1", city: "Cape Town", continent: "Africa"),
        .init(code: "il-central-1", city: "Tel Aviv", continent: "Middle East"),
        .init(code: "me-central-1", city: "UAE", continent: "Middle East"),
        .init(code: "me-south-1", city: "Bahrain", continent: "Middle East"),
        .init(code: "ap-east-1", city: "Hong Kong", continent: "Asia Pacific"),
        .init(code: "ap-east-2", city: "Taipei", continent: "Asia Pacific"),
        .init(code: "ap-south-1", city: "Mumbai", continent: "Asia Pacific"),
        .init(code: "ap-south-2", city: "Hyderabad", continent: "Asia Pacific"),
        .init(code: "ap-southeast-1", city: "Singapore", continent: "Asia Pacific"),
        .init(code: "ap-southeast-2", city: "Sydney", continent: "Asia Pacific"),
        .init(code: "ap-southeast-3", city: "Jakarta", continent: "Asia Pacific"),
        .init(code: "ap-southeast-4", city: "Melbourne", continent: "Asia Pacific"),
        .init(code: "ap-southeast-5", city: "Kuala Lumpur", continent: "Asia Pacific"),
        .init(code: "ap-southeast-7", city: "Bangkok", continent: "Asia Pacific"),
        .init(code: "ap-northeast-1", city: "Tokyo", continent: "Asia Pacific"),
        .init(code: "ap-northeast-2", city: "Seoul", continent: "Asia Pacific"),
        .init(code: "ap-northeast-3", city: "Osaka", continent: "Asia Pacific"),
    ]

    static let wasabi: [RegionInfo] = [
        .init(code: "us-east-1", city: "Virginia", continent: "North America"),
        .init(code: "us-east-2", city: "Virginia", continent: "North America"),
        .init(code: "us-central-1", city: "Texas", continent: "North America"),
        .init(code: "us-west-1", city: "Oregon", continent: "North America"),
        .init(code: "ca-central-1", city: "Toronto", continent: "North America"),
        .init(code: "eu-central-1", city: "Amsterdam", continent: "Europe"),
        .init(code: "eu-central-2", city: "Frankfurt", continent: "Europe"),
        .init(code: "eu-west-1", city: "London", continent: "Europe"),
        .init(code: "eu-west-2", city: "Paris", continent: "Europe"),
        .init(code: "eu-south-1", city: "Milan", continent: "Europe"),
        .init(code: "ap-northeast-1", city: "Tokyo", continent: "Asia Pacific"),
        .init(code: "ap-northeast-2", city: "Osaka", continent: "Asia Pacific"),
        .init(code: "ap-southeast-1", city: "Singapore", continent: "Asia Pacific"),
        .init(code: "ap-southeast-2", city: "Sydney", continent: "Asia Pacific"),
    ]

    static let backblaze: [RegionInfo] = [
        .init(code: "us-west-000", city: "Sacramento", continent: "North America"),
        .init(code: "us-west-001", city: "Sacramento", continent: "North America"),
        .init(code: "us-west-002", city: "Sacramento", continent: "North America"),
        .init(code: "us-west-004", city: "Phoenix", continent: "North America"),
        .init(code: "us-east-005", city: "Reston", continent: "North America"),
        .init(code: "eu-central-003", city: "Amsterdam", continent: "Europe"),
    ]

    static let r2: [RegionInfo] = [
        .init(code: "auto", city: "Automatic", continent: "Global"),
    ]

    static let digitalOcean: [RegionInfo] = [
        .init(code: "nyc3", city: "New York", continent: "North America"),
        .init(code: "sfo2", city: "San Francisco", continent: "North America"),
        .init(code: "sfo3", city: "San Francisco", continent: "North America"),
        .init(code: "tor1", city: "Toronto", continent: "North America"),
        .init(code: "ams3", city: "Amsterdam", continent: "Europe"),
        .init(code: "fra1", city: "Frankfurt", continent: "Europe"),
        .init(code: "lon1", city: "London", continent: "Europe"),
        .init(code: "sgp1", city: "Singapore", continent: "Asia Pacific"),
        .init(code: "blr1", city: "Bangalore", continent: "Asia Pacific"),
        .init(code: "syd1", city: "Sydney", continent: "Asia Pacific"),
    ]

    static let linode: [RegionInfo] = [
        .init(code: "us-east-1", city: "Newark", continent: "North America"),
        .init(code: "us-iad-1", city: "Washington, DC", continent: "North America"),
        .init(code: "us-ord-1", city: "Chicago", continent: "North America"),
        .init(code: "us-sea-1", city: "Seattle", continent: "North America"),
        .init(code: "us-lax-1", city: "Los Angeles", continent: "North America"),
        .init(code: "us-mia-1", city: "Miami", continent: "North America"),
        .init(code: "br-gru-1", city: "São Paulo", continent: "South America"),
        .init(code: "fr-par-1", city: "Paris", continent: "Europe"),
        .init(code: "nl-ams-1", city: "Amsterdam", continent: "Europe"),
        .init(code: "gb-lon-1", city: "London", continent: "Europe"),
        .init(code: "eu-central-1", city: "Frankfurt", continent: "Europe"),
        .init(code: "it-mil-1", city: "Milan", continent: "Europe"),
        .init(code: "se-sto-1", city: "Stockholm", continent: "Europe"),
        .init(code: "es-mad-1", city: "Madrid", continent: "Europe"),
        .init(code: "in-maa-1", city: "Chennai", continent: "Asia Pacific"),
        .init(code: "ap-south-1", city: "Singapore", continent: "Asia Pacific"),
        .init(code: "id-cgk-1", city: "Jakarta", continent: "Asia Pacific"),
        .init(code: "jp-osa-1", city: "Osaka", continent: "Asia Pacific"),
        .init(code: "au-mel-1", city: "Melbourne", continent: "Asia Pacific"),
    ]

    static let scaleway: [RegionInfo] = [
        .init(code: "fr-par", city: "Paris", continent: "Europe"),
        .init(code: "nl-ams", city: "Amsterdam", continent: "Europe"),
        .init(code: "pl-waw", city: "Warsaw", continent: "Europe"),
    ]

    static let mega: [RegionInfo] = [
        .init(code: "eu-amsterdam", city: "Amsterdam", continent: "Europe"),
        .init(code: "eu-luxembourg", city: "Bettembourg", continent: "Europe"),
        .init(code: "eu-paris", city: "Paris", continent: "Europe"),
        .init(code: "eu-barcelona", city: "Barcelona", continent: "Europe"),
        .init(code: "ca-montreal", city: "Montreal", continent: "North America"),
        .init(code: "ca-vancouver", city: "Vancouver", continent: "North America"),
        .init(code: "ap-tokyo", city: "Tokyo", continent: "Asia Pacific"),
    ]

    static let synology: [RegionInfo] = [
        .init(code: "us-001", city: "US Endpoint 1 · Seattle", continent: "North America"),
        .init(code: "us-002", city: "US Endpoint 2", continent: "North America"),
        .init(code: "us-003", city: "US Endpoint 3", continent: "North America"),
        .init(code: "eu-001", city: "EU Endpoint 1 · Frankfurt", continent: "Europe"),
        .init(code: "eu-002", city: "EU Endpoint 2", continent: "Europe"),
        .init(code: "eu-003", city: "EU Endpoint 3", continent: "Europe"),
        .init(code: "eu-004", city: "EU Endpoint 4", continent: "Europe"),
        .init(code: "tw-001", city: "TW Endpoint 1 · Taiwan", continent: "Asia Pacific"),
    ]
}
