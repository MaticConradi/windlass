//
//  DestinationCollisionTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

/// Two items written to one key would race, the last silently replacing the rest — and a move
/// would then delete both sources — so such a batch is refused before anything is written.
struct DestinationCollisionTests {
    @Test func distinctKeysHaveNoDuplicate() {
        #expect(TransferEngine.firstDuplicate(in: ["a", "b", "c"]) == nil)
    }

    @Test func theFirstRepeatedKeyIsReported() {
        #expect(TransferEngine.firstDuplicate(in: ["a", "b", "b", "a"]) == "b")
    }

    @Test func theRefusalNamesTheKey() {
        let message = S3Error.message(for: TransferError.destinationCollision(key: "backup/report.pdf"))

        #expect(message.contains("“backup/report.pdf”"))
    }
}
