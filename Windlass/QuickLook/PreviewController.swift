//
//  PreviewController.swift
//  Windlass
//

import Foundation
import Observation

/// Backs a window's Quick Look preview: downloads an object to a temp file and exposes its URL
/// for `.quickLookPreview`, reporting the download's progress meanwhile. Main-actor isolated;
/// download I/O runs on the `S3Service` actor.
@Observable
final class PreviewController {
    /// A preview's download: what it is, and how far along.
    struct Loading {
        let fileName: String
        /// The fraction downloaded. Thread-safe, so the download reports into it from wherever it
        /// runs, and a `ProgressView` follows it directly. Indeterminate until the size is known.
        let progress: Progress
    }

    /// The file Quick Look shows, or `nil` while there's none to show.
    var url: URL?
    /// The download under way for the next preview, or `nil` when none is.
    private(set) var loading: Loading?
    /// Why the last preview couldn't be shown, or `nil`. Cleared by the alert that shows it.
    var failure: String?

    private let s3: S3Service
    @ObservationIgnored private var task: Task<Void, Never>?

    init(s3: S3Service) {
        self.s3 = s3
    }

    /// Downloads `item` and shows it in Quick Look, superseding any preview still downloading.
    /// - Parameters:
    ///   - item: The object to preview; anything else is ignored.
    ///   - connectionID: The connection the object belongs to.
    func preview(_ item: S3Item, connectionID: UUID) {
        guard item.kind == .object, let bucket = item.bucket else { return }
        task?.cancel()
        // Drop the previous object now: a lingering URL would keep Quick Look showing the last
        // object while this one downloads, or after it fails.
        url = nil
        failure = nil
        let progress = Progress(totalUnitCount: -1)
        loading = Loading(fileName: item.name, progress: progress)

        let key = item.key
        let fileName = item.name
        let memberID = item.memberID
        task = Task { [weak self, s3] in
            do {
                let destination = try await ScratchDownload.withScratchSession(connectionID: connectionID, s3: s3) { directory in
                    // The name comes from a server-supplied key, so it mustn't be able to walk
                    // out of the scratch directory.
                    guard let destination = S3Path.fileURL(forKey: fileName, underPrefix: "", in: directory) else {
                        throw S3Error.invalidConfiguration("“\(fileName)” isn’t a name that can be saved as a file.")
                    }
                    try await s3.download(connectionID: connectionID, bucket: bucket, key: key, to: destination,
                                          memberID: memberID) { fraction in
                        progress.totalUnitCount = 100
                        progress.completedUnitCount = Int64(fraction * 100)
                    }
                    return destination
                }
                // Superseded or cancelled: whatever cancelled it owns the state now.
                guard !Task.isCancelled else { return }
                self?.url = destination
            } catch {
                guard !Task.isCancelled else { return }
                self?.failure = "Couldn’t download “\(fileName)” for Quick Look. \(S3Error.message(for: error))"
            }
            self?.loading = nil
        }
    }

    /// Stops the download for a preview that hasn't appeared yet — from its Cancel button, or
    /// because the window moved on before it arrived. A preview already showing stays.
    func cancelLoading() {
        guard loading != nil else { return }
        task?.cancel()
        task = nil
        loading = nil
    }
}
