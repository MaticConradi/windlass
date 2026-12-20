//
//  Fixtures.swift
//  Windlass
//

#if DEBUG
import Foundation

/// Sample values shared by SwiftUI previews and unit tests, so both exercise the same
/// realistic data instead of each inventing its own. Compiled only in debug builds.
nonisolated enum Fixtures {
    /// A fixed reference date, so previews and test expectations stay deterministic.
    static let date = Date(timeIntervalSince1970: 1_750_000_000)

    static let bucket = S3Item(kind: .bucket, name: "photos", key: "", bucket: "photos", lastModified: date)

    static let folder = S3Item(kind: .folder, name: "2026", key: "trips/2026/", bucket: "photos")

    static let object = S3Item(
        kind: .object,
        name: "sunset.jpg",
        key: "trips/2026/sunset.jpg",
        bucket: "photos",
        size: 2_400_000,
        lastModified: date,
        eTag: "\"9f86d081884c7d65\"",
        storageClass: "STANDARD"
    )

    /// A mixed listing — folders ahead of objects, as the browser displays them.
    static let items: [S3Item] = [
        folder,
        S3Item(kind: .folder, name: "raw", key: "trips/raw/", bucket: "photos"),
        object,
        S3Item(kind: .object, name: "notes.md", key: "trips/notes.md", bucket: "photos",
               size: 1_820, lastModified: date, storageClass: "STANDARD"),
        S3Item(kind: .object, name: "archive.zip", key: "trips/archive.zip", bucket: "photos",
               size: 734_003_200, lastModified: date, storageClass: "GLACIER"),
    ]

    static let connection = Connection(
        name: "Prod Backups",
        preset: ProviderPreset.aws,
        region: "us-east-1",
        defaultBucket: "photos"
    )

    static let metadata = ObjectMetadata(
        headers: ObjectHeaders(contentType: "image/jpeg", cacheControl: "max-age=3600",
                               metadata: ["camera": "X-T5", "lens": "23mm"]),
        contentLength: 2_400_000,
        eTag: "\"9f86d081884c7d65\"",
        lastModified: date,
        storageClass: "STANDARD"
    )
}
#endif
