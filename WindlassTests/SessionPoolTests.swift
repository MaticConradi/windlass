//
//  SessionPoolTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

/// Reconfiguring `S3Service`'s pooled sessions after a connection is edited. Opening a session
/// builds its clients but sends nothing, so none of this touches the network — and every test
/// closes what it opens, since Soto asserts on a client that is released without shutting down.
struct SessionPoolTests {
    private let credentials = Credentials(accessKeyID: "AKIA_TEST", secretAccessKey: "secret")

    @Test func reconfiguringKeepsTheHoldersAndRetiresTheOldClients() async throws {
        let s3 = S3Service()
        var connection = Connection(name: "A", preset: ProviderPreset.aws, region: "us-east-1")
        try await s3.retain(connection, credentials: credentials)

        connection.region = "eu-west-1"
        await s3.reconfigure(connection, credentials: credentials)

        // Still one session with one holder; the replaced clients wait for it to close.
        #expect(await s3.referenceCount(for: connection.id) == 1)
        #expect(await s3.retiredClientCount(for: connection.id) == 1)

        await s3.release(connection.id)
        #expect(await s3.openSessionIDs.isEmpty)
    }

    @Test func aConfigurationThatCannotBuildAClientKeepsTheCurrentOne() async throws {
        let s3 = S3Service()
        let connection = Connection(name: "A", preset: ProviderPreset.aws, region: "us-east-1")
        try await s3.retain(connection, credentials: credentials)

        // Blank credentials can't sign anything, so the session carries on as it was.
        await s3.reconfigure(connection, credentials: Credentials.empty)

        #expect(await s3.retiredClientCount(for: connection.id) == 0)
        #expect(await s3.referenceCount(for: connection.id) == 1)

        await s3.release(connection.id)
        #expect(await s3.openSessionIDs.isEmpty)
    }

    @Test func reconfiguringAConnectionWithNoOpenSessionOpensNothing() async {
        let s3 = S3Service()

        await s3.reconfigure(Connection(name: "A", preset: ProviderPreset.aws, region: "us-east-1"),
                             credentials: credentials)

        #expect(await s3.openSessionIDs.isEmpty)
    }

    @Test func anAggregateEditReachesItsMembersStandaloneSessions() async throws {
        let s3 = S3Service()
        let member = ConnectionMember(region: "us-001")
        let aggregate = Connection(name: "C2", preset: try #require(ProviderPreset.known(id: "synologyC2")),
                                   members: [member])
        // A transfer opens the member's standalone session, keyed by the member's id.
        try await s3.retain(member.asConnection(parent: aggregate), credentials: credentials)

        await s3.reconfigure(aggregate, credentials: nil, memberCredentials: [member.id: credentials])

        #expect(await s3.retiredClientCount(for: member.id) == 1)

        await s3.release(member.id)
        #expect(await s3.openSessionIDs.isEmpty)
    }
}
