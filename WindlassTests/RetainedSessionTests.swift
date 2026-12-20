//
//  RetainedSessionTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

struct RetainedSessionTests {
    private func connection(name: String) -> Connection {
        Connection(name: name, preset: ProviderPreset.aws, region: "us-east-1")
    }

    private let creds = Credentials(accessKeyID: "AKIA_TEST", secretAccessKey: "secret")

    @Test func swapRetainsExactlyOneSession() async throws {
        let s3 = S3Service()
        let session = RetainedSession(s3: s3)
        let a = connection(name: "A")

        try await session.swap(to: a, credentials: creds)

        #expect(session.connectionID == a.id)
        #expect(await s3.referenceCount(for: a.id) == 1)
        #expect(await s3.openSessionIDs == [a.id])

        await session.release()
        #expect(await s3.openSessionIDs.isEmpty)
    }

    @Test func swappingToAnotherConnectionReleasesTheFirst() async throws {
        let s3 = S3Service()
        let session = RetainedSession(s3: s3)
        let a = connection(name: "A")
        let b = connection(name: "B")

        try await session.swap(to: a, credentials: creds)
        try await session.swap(to: b, credentials: creds)

        #expect(await s3.referenceCount(for: a.id) == 0)
        #expect(await s3.referenceCount(for: b.id) == 1)
        #expect(await s3.openSessionIDs == [b.id])

        await session.release()
        #expect(await s3.openSessionIDs.isEmpty)
    }

    @Test func reSelectingTheSameConnectionNeverDropsToZero() async throws {
        let s3 = S3Service()
        let session = RetainedSession(s3: s3)
        let a = connection(name: "A")

        try await session.swap(to: a, credentials: creds)
        // Retain-before-release: the refcount bumps to 2 then back to 1, so the client is
        // never rebuilt and a transfer holding the same session is never torn down.
        try await session.swap(to: a, credentials: creds)

        #expect(await s3.referenceCount(for: a.id) == 1)
        #expect(await s3.openSessionIDs == [a.id])

        await session.release()
        #expect(await s3.openSessionIDs.isEmpty)
    }

    @Test func aFailedSwapReleasesThePreviousSessionAndClears() async throws {
        let s3 = S3Service()
        let session = RetainedSession(s3: s3)
        let a = connection(name: "A")

        try await session.swap(to: a, credentials: creds)

        // An unresolvable connection (blank region for AWS) makes `retain` throw.
        let broken = Connection(name: "broken", preset: ProviderPreset.custom, customHost: "")
        await #expect(throws: Error.self) {
            try await session.swap(to: broken, credentials: self.creds)
        }

        #expect(session.connectionID == nil)
        #expect(await s3.referenceCount(for: a.id) == 0)
        #expect(await s3.openSessionIDs.isEmpty)
    }

    // Regression: two selections in quick succession both read the same "previous" handle
    // before either retain finished, so one session was released twice and the other never.
    @Test func anOvertakenSwapReleasesWhatItRetained() async throws {
        let s3 = S3Service()
        let session = RetainedSession(s3: s3)
        let a = connection(name: "A")
        let b = connection(name: "B")

        // Both tasks start before either retain returns, and the swap to `b` is the newer call.
        let first = Task { try await session.swap(to: a, credentials: creds) }
        let second = Task { try await session.swap(to: b, credentials: creds) }

        await #expect(throws: CancellationError.self) { try await first.value }
        try await second.value

        #expect(session.connectionID == b.id)
        #expect(await s3.referenceCount(for: a.id) == 0)
        #expect(await s3.openSessionIDs == [b.id])

        await session.release()
        #expect(await s3.openSessionIDs.isEmpty)
    }

    @Test func aReleaseOvertakesASwapInFlight() async throws {
        let s3 = S3Service()
        let session = RetainedSession(s3: s3)

        let swap = Task { try await session.swap(to: connection(name: "A"), credentials: creds) }
        let release = Task { await session.release() }

        await #expect(throws: CancellationError.self) { try await swap.value }
        await release.value

        #expect(session.connectionID == nil)
        #expect(await s3.openSessionIDs.isEmpty)
    }

    @Test func releaseIsIdempotent() async throws {
        let s3 = S3Service()
        let session = RetainedSession(s3: s3)

        await session.release()
        try await session.swap(to: connection(name: "A"), credentials: creds)
        await session.release()
        await session.release()

        #expect(session.connectionID == nil)
        #expect(await s3.openSessionIDs.isEmpty)
    }
}
