//
//  ResumableDownloader.swift
//  Windlass
//

import Foundation
import NIOCore
import SotoS3

/// Streams an S3 object to a local file, resuming from the bytes already written after a
/// transient transport failure so a blip near the end of a large object doesn't restart it.
///
/// `download` is `@concurrent`, so its synchronous disk writes run off the `S3Service` actor
/// that calls it — a multi-GB download otherwise blocks every listing, head, and release behind
/// each chunk's `FileHandle.write`. (Merely `nonisolated` wouldn't do: a `nonisolated` async
/// function runs on its caller's actor.)
nonisolated enum ResumableDownloader {
    /// Streams `bucket`/`key` into a new file at `fileURL`. A partial file is removed on failure
    /// or cancellation.
    ///
    /// The file is created exclusively: should something already be at `fileURL` — a file saved
    /// there since the name was chosen, or one whose name differs only in case — the download
    /// fails rather than overwrite it, and leaves it alone.
    ///
    /// A resumed request names the ETag of the response that started the file, and checks the
    /// one it gets back for a provider that ignores the condition, so an object replaced
    /// mid-download fails the download rather than leaving a file stitched together from two
    /// versions.
    /// - Parameters:
    ///   - s3: The client that serves `bucket`.
    ///   - bucket: The bucket to read from.
    ///   - key: The object key to read.
    ///   - fileURL: The local file the object is written to.
    ///   - logger: The logger backoff is announced on.
    ///   - onProgress: Invoked with fractional progress (0...1), at most once per 1% advanced.
    /// - Returns: The object's headers, from the response that started the file.
    /// - Throws: `CancellationError` when cancelled, otherwise the mapped `S3Error` — including
    ///   when a file already exists at `fileURL`.
    @concurrent static func download(
        _ s3: S3, bucket: String, key: String, to fileURL: URL,
        logger: Logger, onProgress: @Sendable (Double) -> Void
    ) async throws -> ObjectHeaders {
        do {
            try Data().write(to: fileURL, options: .withoutOverwriting)
        } catch {
            throw S3Error.propagating(error)
        }
        do {
            // Reads hit the same transient connection drops as uploads — a stale
            // keep-alive socket (`HTTPParserError.invalidEOFState`), a reset, or a
            // streamed body the far end cut mid-flight. Rather than restart the whole
            // GET on each blip, resume with a `Range: bytes=<written>-` header and
            // append to the file, so a hiccup near the end of a multi-GB object doesn't
            // re-download (and re-pay egress for) everything and rewind the progress bar.
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }

            var written: Int64 = 0
            var total: Int64 = 0
            var lastReported = -1.0
            var attempt = 0
            // Of the response that started the file: what it is, and which version.
            var headers = ObjectHeaders()
            var eTag: String?

            while true {
                try Task.checkCancellation()
                let writtenBeforeAttempt = written
                do {
                    let resuming = written > 0
                    let output = try await s3.getObject(.init(
                        bucket: bucket, ifMatch: resuming ? eTag : nil, key: key,
                        range: resuming ? "bytes=\(written)-" : nil
                    ), logger: logger)

                    // If we asked to resume but the server sent a full 200 (no
                    // Content-Range), it ignored the Range — start over so we don't
                    // append a second copy of the whole body.
                    if resuming, output.contentRange == nil {
                        try handle.truncate(atOffset: 0)
                        written = 0
                        lastReported = -1.0
                    }
                    if written == 0 {
                        headers = ObjectHeaders(output)
                        eTag = output.eTag
                    } else if let eTag, let served = output.eTag, served != eTag {
                        throw S3Error.objectChanged
                    }
                    if total == 0 {
                        total = totalSize(fromContentRange: output.contentRange)
                            ?? (output.contentLength.map { $0 + written } ?? 0)
                    }

                    try handle.seekToEnd()
                    for try await chunk in output.body {
                        try Task.checkCancellation()
                        try handle.write(contentsOf: Data(chunk.readableBytesView))
                        written += Int64(chunk.readableBytes)
                        if total > 0 {
                            let fraction = min(1.0, Double(written) / Double(total))
                            if fraction - lastReported >= 0.01 {
                                lastReported = fraction
                                onProgress(fraction)
                            }
                        }
                    }
                    break // stream drained cleanly
                } catch {
                    // The budget covers consecutive failures, not the whole transfer: an
                    // attempt that moved bytes proves the connection is working again, so
                    // a multi-hour download isn't capped at 8 lifetime hiccups.
                    if written > writtenBeforeAttempt { attempt = 0 }
                    attempt += 1
                    try await RetryPolicy.backoffOrThrow(error, attempt: attempt,
                                                         maxAttempts: RetryPolicy.defaultMaxAttempts,
                                                         label: "getObject \(key)",
                                                         note: "resuming from byte \(written)", logger: logger)
                }
            }
            onProgress(1.0)
            return headers
        } catch {
            try? FileManager.default.removeItem(at: fileURL)
            throw S3Error.propagating(error)
        }
    }

    /// The total object size named by a `Content-Range` header.
    /// - Parameter contentRange: A `bytes start-end/total` header value.
    /// - Returns: The total size, or `nil` when the header is absent, malformed, or reports
    ///   an unknown total (`*`).
    static func totalSize(fromContentRange contentRange: String?) -> Int64? {
        guard let contentRange, let slash = contentRange.lastIndex(of: "/") else { return nil }
        return Int64(contentRange[contentRange.index(after: slash)...])
    }
}
