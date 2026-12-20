//
//  DropRouterTests.swift
//  WindlassTests
//

import AppKit
import Foundation
import Testing
@testable import Windlass

struct DropRouterTests {

    // MARK: Fixtures

    static let connectionA = UUID()
    static let connectionB = UUID()

    /// A drag of `photos/trips/sunset.jpg` out of `photos/trips/` on connection A.
    static func objectDrag(
        connectionID: UUID = connectionA,
        bucket: String = "photos",
        sourcePrefix: String = "trips/",
        memberID: UUID? = nil
    ) -> S3ItemDragPayload {
        S3ItemDragPayload(
            connectionID: connectionID, bucket: bucket, memberID: memberID,
            sourcePrefix: sourcePrefix,
            items: [S3Item(kind: .object, name: "sunset.jpg",
                           key: sourcePrefix + "sunset.jpg", bucket: bucket)]
        )
    }

    static func folderDrag(key: String = "trips/2026/", name: String = "2026",
                           sourcePrefix: String = "trips/") -> S3ItemDragPayload {
        S3ItemDragPayload(
            connectionID: connectionA, bucket: "photos", memberID: nil,
            sourcePrefix: sourcePrefix,
            items: [S3Item(kind: .folder, name: name, key: key, bucket: "photos")]
        )
    }

    static func bucketDrag(name: String = "photos") -> S3ItemDragPayload {
        S3ItemDragPayload(
            connectionID: connectionA, bucket: "", memberID: nil, sourcePrefix: "",
            items: [S3Item(kind: .bucket, name: name, key: "", bucket: nil)]
        )
    }

    static func location(_ connectionID: UUID = connectionA, bucket: String? = "photos",
                         prefix: String = "", memberID: UUID? = nil) -> S3Location {
        S3Location(connectionID: connectionID, bucket: bucket, prefix: prefix, memberID: memberID)
    }

    // MARK: Operation — Finder semantics

    @Test func samePlaceIsAMove() {
        let operation = DropRouter.operation(for: Self.objectDrag(), to: Self.location(prefix: "archive/"))
        #expect(operation == .move)
    }

    @Test func crossingConnectionsCopiesSoTheSourceSurvives() {
        let operation = DropRouter.operation(
            for: Self.objectDrag(),
            to: Self.location(Self.connectionB, bucket: "backup")
        )
        #expect(operation == .copy)
    }

    @Test func crossingBucketsOnOneConnectionStillMoves() {
        let operation = DropRouter.operation(for: Self.objectDrag(), to: Self.location(bucket: "archive"))
        #expect(operation == .move)
    }

    // MARK: Operation — modifier keys

    @Test func optionForcesCopyWithinAConnection() {
        let operation = DropRouter.operation(
            for: Self.objectDrag(), to: Self.location(prefix: "archive/"), modifiers: .option
        )
        #expect(operation == .copy)
    }

    @Test func commandForcesMoveAcrossConnections() {
        let operation = DropRouter.operation(
            for: Self.objectDrag(), to: Self.location(Self.connectionB, bucket: "backup"),
            modifiers: .command
        )
        #expect(operation == .move)
    }

    @Test func modifiersCannotRescueAForbiddenDrop() {
        // Still a no-op drop into its own folder, held keys or not.
        let operation = DropRouter.operation(
            for: Self.objectDrag(), to: Self.location(prefix: "trips/"), modifiers: .option
        )
        #expect(operation == nil)
    }

    // MARK: Validation

    @Test func droppingIntoItsOwnFolderIsANoOp() {
        #expect(!DropRouter.isAllowed(Self.objectDrag(), to: Self.location(prefix: "trips/")))
    }

    @Test func theSamePrefixOnAnotherConnectionIsFine() {
        // Same prefix string, different account — a real migration, not a no-op.
        #expect(DropRouter.isAllowed(
            Self.objectDrag(),
            to: Self.location(Self.connectionB, bucket: "photos", prefix: "trips/")
        ))
    }

    @Test func aFolderCannotBeDroppedIntoItself() {
        #expect(!DropRouter.isAllowed(Self.folderDrag(), to: Self.location(prefix: "trips/2026/")))
    }

    @Test func aFolderCannotBeDroppedIntoItsOwnDescendant() {
        #expect(!DropRouter.isAllowed(Self.folderDrag(), to: Self.location(prefix: "trips/2026/july/")))
    }

    @Test func aFolderCanBeDroppedIntoASiblingWithASharedNamePrefix() {
        // "trips/2026-old/" starts with "trips/2026" as a *string* but isn't inside
        // "trips/2026/" — the guard has to compare on the key including its slash.
        #expect(DropRouter.isAllowed(Self.folderDrag(), to: Self.location(prefix: "trips/2026-old/")))
    }

    @Test func theBucketListIsNotADestination() {
        #expect(!DropRouter.isAllowed(Self.objectDrag(), to: Self.location(bucket: nil)))
    }

    @Test func anEmptySelectionIsRejected() {
        let empty = S3ItemDragPayload(connectionID: Self.connectionA, bucket: "photos",
                                      memberID: nil, sourcePrefix: "", items: [])
        #expect(!DropRouter.isAllowed(empty, to: Self.location(prefix: "archive/")))
    }

    @Test func aBucketCannotBePouredIntoItself() {
        #expect(!DropRouter.isAllowed(Self.bucketDrag(), to: Self.location(bucket: "photos")))
    }

    @Test func aBucketCanBePouredIntoADifferentBucket() {
        #expect(DropRouter.isAllowed(Self.bucketDrag(), to: Self.location(bucket: "archive")))
    }

    // Regression: buckets are tagged with the aggregate member they were listed from, while
    // the payload carries one member for the whole drag. When those disagreed, the self-pour
    // guard was skipped — every object copied onto its own key, and a move then deleted them.
    @Test func aBucketCannotBePouredIntoItselfAcrossAMemberMismatch() {
        #expect(!DropRouter.isAllowed(
            Self.bucketDrag(),
            to: Self.location(bucket: "photos", memberID: UUID())
        ))
    }

    @Test func aBucketDroppedOnItselfIsForbiddenNotAMove() {
        let operation = DropRouter.operation(
            for: Self.bucketDrag(),
            to: Self.location(bucket: "photos", memberID: UUID())
        )
        #expect(operation == nil)
    }

    @Test func aDifferentMemberOfAnAggregateCountsAsADifferentPlace() {
        let member = UUID()
        // Same connection id, different member — an object at the same prefix is not a no-op,
        // because the member selects a different endpoint.
        #expect(DropRouter.isAllowed(
            Self.objectDrag(),
            to: Self.location(prefix: "trips/", memberID: member)
        ))
    }

    // Identity is deliberately asymmetric: "is this a no-op?" compares the exact endpoint
    // (connection *and* member), while "move or copy?" compares the connection the user sees
    // in the sidebar. Crossing members of one aggregate is still a move to them.
    @Test func crossingMembersOfOneAggregateStillMoves() {
        let operation = DropRouter.operation(
            for: Self.objectDrag(),
            to: Self.location(prefix: "archive/", memberID: UUID())
        )
        #expect(operation == .move)
    }
}
