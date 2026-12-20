//
//  ConnectionStoreLoadingTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

/// How `ConnectionStore` treats the state of `connections.json` at launch. Only loading is
/// exercised — nothing here saves, so no Keychain items are written.
struct ConnectionStoreLoadingTests {
    @Test func aMissingFileIsAFirstLaunchAndStaysSavable() throws {
        let dir = try TemporaryDirectory()

        let store = ConnectionStore(fileURL: dir.url.appendingPathComponent("connections.json"))

        #expect(store.connections.isEmpty)
        #expect(!store.persistDisabled)
    }

    @Test func anUnreadableFileDisablesSavingRatherThanLookingEmpty() throws {
        let dir = try TemporaryDirectory()
        let file = dir.url.appendingPathComponent("connections.json")
        try Data("[]".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }

        let store = ConnectionStore(fileURL: file)

        // Treating this like a first launch would let the next save overwrite every
        // connection the file holds.
        #expect(store.connections.isEmpty)
        #expect(store.persistDisabled)
    }
}
