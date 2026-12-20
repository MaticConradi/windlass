//
//  DropRoutingTests.swift
//  WindlassTests
//

import AppKit
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Windlass

/// How a drop decides whether it's an in-app item drag or a Finder file drop: by reading our own
/// type straight off the drag pasteboard (`FileDropSupport.inAppPayload(from:)`).
///
/// Not through `DropInfo.itemProviders(for:)`, for two reasons found the hard way. It's lenient on
/// macOS and hands back a Finder drag's provider for our private type too. And for our own drags —
/// which also carry a file promise — building those providers *receives the promises*, downloading
/// every dragged object just to read the payload beside it.
struct DropRoutingTests {

    /// Shared, because `union(of:)` refuses to merge payloads from different origins.
    static let connection = UUID()

    static func payload(_ names: [String]) -> S3ItemDragPayload {
        S3ItemDragPayload(
            connectionID: connection, bucket: "photos", memberID: nil, sourcePrefix: "trips/",
            items: names.map { S3Item(kind: .object, name: $0, key: "trips/" + $0, bucket: "photos") }
        )
    }

    /// A private pasteboard holding one item per payload under `type` — what a drag of table rows
    /// puts on the drag pasteboard.
    static func pasteboard(_ payloads: [S3ItemDragPayload],
                           type: String = UTType.s3ItemDrag.identifier.lowercased()) throws -> NSPasteboard {
        let pasteboard = NSPasteboard(name: .init("DropRoutingTests-\(UUID().uuidString)"))
        pasteboard.clearContents()
        let items = try payloads.map { payload in
            let item = NSPasteboardItem()
            item.setData(try JSONEncoder().encode(payload), forType: .init(type))
            return item
        }
        pasteboard.writeObjects(items)
        return pasteboard
    }

    @Test func anInAppDragDecodesToItsPayload() throws {
        let pasteboard = try Self.pasteboard([Self.payload(["a.jpg"])])
        defer { pasteboard.releaseGlobally() }

        #expect(FileDropSupport.inAppPayload(from: pasteboard)?.s3Items.map(\.key) == ["trips/a.jpg"])
    }

    /// SwiftUI writes the type lowercased, while pasteboard types compare exactly — so a lookup by
    /// the declared identifier ("si.conradi.Windlass…") found nothing. Either spelling must work.
    @Test(arguments: [UTType.s3ItemDrag.identifier, UTType.s3ItemDrag.identifier.lowercased()])
    func theTypeIsMatchedWhateverItsCase(type: String) throws {
        let pasteboard = try Self.pasteboard([Self.payload(["a.jpg"])], type: type)
        defer { pasteboard.releaseGlobally() }

        #expect(FileDropSupport.inAppPayload(from: pasteboard) != nil)
    }

    @Test func aMultiRowDragMergesEveryItem() throws {
        // A multi-row drag puts one item per selected row on the pasteboard, so taking only the
        // first would silently drop the rest of the selection.
        let pasteboard = try Self.pasteboard([Self.payload(["a.jpg"]), Self.payload(["b.jpg"])])
        defer { pasteboard.releaseGlobally() }

        let keys = FileDropSupport.inAppPayload(from: pasteboard)?.s3Items.map(\.key) ?? []
        #expect(Set(keys) == ["trips/a.jpg", "trips/b.jpg"])
    }

    /// The regression test for Finder drops that vanished: a Finder drag has nothing of ours, so
    /// it goes down the upload path.
    @Test func aFinderDragCarriesNoPayloadSoItUploads() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("DropRoutingTests-\(UUID().uuidString).txt")
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let pasteboard = NSPasteboard(name: .init("DropRoutingTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects([file as NSURL])

        #expect(FileDropSupport.inAppPayload(from: pasteboard) == nil)
        #expect(FileDropSupport.fileURLs(from: pasteboard).map(\.lastPathComponent) == [file.lastPathComponent])
    }

    @Test func anEmptyPasteboardCarriesNothing() {
        let pasteboard = NSPasteboard(name: .init("DropRoutingTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()

        #expect(FileDropSupport.inAppPayload(from: pasteboard) == nil)
    }

    // MARK: Confirming an in-app drop

    /// The system drag pasteboard can hold an earlier drag's items — a drag from a Dock stack
    /// doesn't use it — so an in-app drop acts only on items it and the app's own drag agree on.
    @Test func anInAppDropNeedsTheAppsDragAndThePasteboardToAgree() {
        let a = Self.payload(["a.jpg"])
        let b = Self.payload(["b.jpg"])

        #expect(FileDropSupport.confirmedInAppPayload(started: a, onDragPasteboard: a) == a)
        #expect(FileDropSupport.confirmedInAppPayload(started: a, onDragPasteboard: b) == nil)
        #expect(FileDropSupport.confirmedInAppPayload(started: nil, onDragPasteboard: a) == nil,
                "a drag from another copy of the app")
        #expect(FileDropSupport.confirmedInAppPayload(started: a, onDragPasteboard: nil) == nil)
    }

    // MARK: Which files a file drop uploads

    @Test func theDroppedFilesAreUploadedNotAnEarlierDragsFiles() {
        let dropped = [URL(filePath: "/Users/me/Downloads/fresh")]
        let leftover = [URL(filePath: "/Users/me/.Trash/old")]

        #expect(FileDropSupport.uploadURLs(dropped: dropped, pasteboard: leftover) == dropped)
    }

    @Test func thePasteboardsURLIsPreferredForTheSameFile() {
        // Read through `NSURL`, the pasteboard's URL carries the sandbox extension; matched by
        // path, however the two spell it.
        let dropped = [URL(filePath: "/Users/me/Downloads/report.pdf")]
        let fromPasteboard = URL(filePath: "/Users/me/Downloads/./report.pdf")

        let urls = FileDropSupport.uploadURLs(dropped: dropped, pasteboard: [fromPasteboard])

        #expect(urls.count == 1 && urls[0] == fromPasteboard)
    }
}
