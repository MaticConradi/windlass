//
//  ObjectDragProvider.swift
//  Windlass
//

import AppKit
import UniformTypeIdentifiers

/// Builds the `NSItemProvider` for dragging a browser item.
///
/// Every row exposes two things: a lazily-materialized file for Finder (an object downloads
/// as a file, a folder or bucket downloads as a directory tree), and an in-app payload so the
/// same drag can land on another folder, breadcrumb, or connection inside the app.
///
/// Materializing runs as a row in the transfers list (`TransferCoordinator.export`), which is
/// where its progress and Cancel show: Finder shows neither for a promised file, and so
/// otherwise a large drop looked like nothing was happening. The drag's own `Progress` is still
/// kept up to date for any receiver that does show it.
enum ObjectDragProvider {
    static func make(for item: S3Item,
                     payload: S3ItemDragPayload?,
                     connectionID: UUID?,
                     transfers: TransferCoordinator) -> NSItemProvider? {
        // A bucket node carries its name rather than a `bucket`; anything else needs one.
        guard item.kind == .bucket || item.bucket != nil else { return nil }
        let provider = NSItemProvider()

        // Materializing anything for Finder needs a live connection.
        if let connectionID {
            provider.suggestedName = item.name
            registerFile(for: item, on: provider, connectionID: connectionID, transfers: transfers)
        }

        // In-app payload for dropping onto a folder, breadcrumb, or sidebar connection.
        // `.ownProcess` so only internal drops see it; Finder still gets the file above.
        if let payload, let data = try? JSONEncoder().encode(payload) {
            provider.registerDataRepresentation(
                forTypeIdentifier: UTType.s3ItemDrag.identifier,
                visibility: .ownProcess
            ) { completion in
                completion(data, nil)
                return nil
            }
        }
        return provider
    }

    /// The type an item is promised to Finder as: a folder for a folder or bucket, and plain data
    /// for every object, whatever its extension.
    ///
    /// Never the object's own type. SwiftUI turns the provider into a file promise and names the
    /// file from `suggestedName` plus the promised type's preferred extension, so "report.pdf"
    /// promised as PDF arrived as "report.pdf.pdf" and "photo.jpg" as "photo.jpg.jpeg". And it
    /// won't promise a plain-text type at all — for a ".txt" or ".md" it promised the in-app
    /// payload's type instead, so Finder received a file holding the drag's JSON rather than the
    /// object. `public.data` has no preferred extension and isn't text, so neither happens: the
    /// file keeps the object's own name, and Finder still types it by that extension.
    nonisolated static func promisedType(for item: S3Item) -> UTType {
        item.isContainer ? .folder : .data
    }

    /// Promises Finder the item as a file — or, for a folder or bucket, a folder — downloaded
    /// only once it's dropped.
    private static func registerFile(for item: S3Item, on provider: NSItemProvider,
                                     connectionID: UUID, transfers: TransferCoordinator) {
        let typeIdentifier = promisedType(for: item).identifier
        provider.registerFileRepresentation(
            forTypeIdentifier: typeIdentifier,
            fileOptions: [],
            visibility: .all
        ) { completion in
            // Both the completion and `Progress` are `Sendable`, so they cross into the
            // download's context as-is. The completion is called exactly once.
            let complete = completion
            let progress = Progress(totalUnitCount: 100)

            let task = Task {
                do {
                    let url = try await transfers.export(item, connectionID: connectionID) { fraction in
                        progress.completedUnitCount = Int64(fraction * 100)
                    }
                    complete(url, false, nil)
                } catch {
                    complete(nil, false, error)
                }
            }
            progress.cancellationHandler = { task.cancel() }
            return progress
        }
    }
}
