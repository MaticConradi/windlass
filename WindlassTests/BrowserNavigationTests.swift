//
//  BrowserNavigationTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

/// Navigation needs no server: the browser moves to a location before listing it, and the
/// listing then fails fast, since no session is open.
struct BrowserNavigationTests {
    private static let folder = S3Location(connectionID: UUID(), bucket: "photos", prefix: "trips/2026/")

    private func makeModel() -> BrowserViewModel {
        // Never written: only loading or saving a connection touches the file.
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("BrowserNavigationTests-\(UUID().uuidString)/connections.json")
        return BrowserViewModel(s3: S3Service(), store: ConnectionStore(fileURL: file))
    }

    @Test func goingUpEntersTheEnclosingFolder() {
        let model = makeModel()
        model.navigate(to: Self.folder)

        model.goUp()

        #expect(model.location == S3Location(connectionID: Self.folder.connectionID,
                                              bucket: "photos", prefix: "trips/"))
    }

    // Regression: the location used to change only once the listing task ran, so a second
    // press before then went up from the old location again instead of climbing further.
    @Test func repeatedPressesClimbALevelEach() {
        let model = makeModel()
        model.navigate(to: Self.folder)

        model.goUp()
        model.goUp()

        #expect(model.location == S3Location(connectionID: Self.folder.connectionID, bucket: "photos"))
    }

    @Test func goingUpIsRecordedSoBackReturns() {
        let model = makeModel()
        model.navigate(to: Self.folder)
        model.goUp()

        #expect(model.canGoBack)
        model.goBack()

        #expect(model.location == Self.folder)
    }

    @Test func aBucketRootGoesUpToTheBucketList() {
        let model = makeModel()
        let bucketRoot = S3Location(connectionID: UUID(), bucket: "photos", memberID: UUID())
        model.navigate(to: bucketRoot)

        #expect(model.canGoUp)
        model.goUp()

        // The bucket list spans the connection, so the member affinity is dropped too.
        #expect(model.location == S3Location(connectionID: bucketRoot.connectionID))
    }

    @Test func theBucketListHasNothingAbove() {
        let model = makeModel()
        let bucketList = S3Location(connectionID: UUID())
        model.navigate(to: bucketList)

        #expect(!model.canGoUp)
        model.goUp()

        #expect(model.location == bucketList)
        #expect(!model.canGoBack)
    }

    @Test func nothingBrowsedHasNothingAbove() {
        #expect(!makeModel().canGoUp)
    }
}
