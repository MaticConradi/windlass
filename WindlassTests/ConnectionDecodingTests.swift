//
//  ConnectionDecodingTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

struct ConnectionDecodingTests {

    // MARK: Lenient Connection decode

    @Test func missingOptionalFieldsBackfillFromPresetDefaults() throws {
        // A record written before `useTLS`/`addressing`/`region` existed must still decode.
        let json = """
        { "id": "\(UUID().uuidString)", "name": "Legacy", "preset": "awsS3" }
        """.data(using: .utf8)!

        let connection = try JSONDecoder().decode(Connection.self, from: json)
        #expect(connection.name == "Legacy")
        #expect(connection.useTLS == true)                        // default
        #expect(connection.addressing == ProviderPreset.aws.defaultAddressing)
        #expect(connection.region == ProviderPreset.aws.defaultRegion)
        #expect(connection.schemaVersion == 1)                    // defaulted for old records
    }

    @Test func missingIdOrNameFailsOnlyThatRecord() {
        // No id → the single record is unusable and should throw (so the array-level
        // FailableDecodable drops just this one).
        let json = #"{ "name": "No ID", "preset": "awsS3" }"#.data(using: .utf8)!
        #expect(throws: (any Error).self) {
            _ = try JSONDecoder().decode(Connection.self, from: json)
        }
    }

    // MARK: Element-wise array decode

    @Test func failableDecodableKeepsGoodRecordsDropsBad() throws {
        let goodID = UUID().uuidString
        let json = """
        [
          { "id": "\(goodID)", "name": "Good", "preset": "awsS3" },
          { "name": "Bad — no id", "preset": "awsS3" }
        ]
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode([FailableDecodable<Connection>].self, from: json)
        let survivors = decoded.compactMap(\.value)
        #expect(decoded.count == 2)
        #expect(survivors.count == 1)
        #expect(survivors.first?.name == "Good")
    }

    // MARK: Unknown provider preservation

    @Test func knownProviderResolvesToCatalogEntry() {
        let preset = ProviderPreset.resolved(id: "awsS3")
        #expect(preset.isKnown)
        #expect(preset.id == "awsS3")
    }

    @Test func unknownProviderIsPreservedAndFlagged() throws {
        let preset = ProviderPreset.resolved(id: "provider-that-was-removed")
        #expect(!preset.isKnown)
        #expect(preset.id == "provider-that-was-removed")

        // The original id must round-trip so the connection recovers if the provider returns.
        let data = try JSONEncoder().encode(preset)
        let decoded = try JSONDecoder().decode(ProviderPreset.self, from: data)
        #expect(decoded.id == "provider-that-was-removed")
        #expect(!decoded.isKnown)
    }

    @Test func connectionWithUnknownProviderIsFlagged() throws {
        let json = """
        { "id": "\(UUID().uuidString)", "name": "Orphan", "preset": "ghost-provider" }
        """.data(using: .utf8)!
        let connection = try JSONDecoder().decode(Connection.self, from: json)
        #expect(connection.hasUnknownProvider)
    }
}
