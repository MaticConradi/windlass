//
//  TransferItemTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

struct TransferItemTests {
    private static func item(_ state: TransferState) -> TransferItem {
        TransferItem(
            id: UUID(),
            direction: .download,
            fileName: "report.pdf",
            bucket: "docs",
            key: "reports/report.pdf",
            localURL: URL(fileURLWithPath: "/tmp/report.pdf"),
            state: state
        )
    }

    @Test func terminalStatesAreFinished() {
        #expect(Self.item(.completed).isFinished)
        #expect(Self.item(.failed("nope")).isFinished)
        #expect(Self.item(.cancelled).isFinished)
    }

    @Test func inFlightStatesAreNotFinished() {
        // `activeCount` and `clearFinished()` both key off this, so a state that is
        // wrongly "unfinished" strands a row in the transfers list forever.
        #expect(!Self.item(.queued).isFinished)
        #expect(!Self.item(.checking).isFinished)
        #expect(!Self.item(.running(0.5)).isFinished)
    }
}
