//
//  RetryPolicy.swift
//  Windlass
//

import AsyncHTTPClient
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import SotoS3

/// Classifies transport failures and paces retries for the S3 layer.
///
/// Pure and `nonisolated`, so both the actor-isolated request loop and the off-actor
/// streaming download can share it. Failures are matched by type, so a dependency update
/// that renames or removes a case breaks the build instead of silently flipping a transient
/// error to fatal (or vice versa).
nonisolated enum RetryPolicy {
    /// How many attempts an operation gets before its failure propagates.
    static let defaultMaxAttempts = 8

    /// Error codes that mean a retry could succeed although the status says otherwise.
    static let transientErrorCodes: Set<String> = ["RequestTimeout", "RequestTimeoutException"]

    /// The `HTTPClientError`s that mean a request timed out or lost its connection, so a retry
    /// on a fresh connection could succeed.
    static let transientHTTPClientErrors: [HTTPClientError] = [
        .deadlineExceeded, .readTimeout, .writeTimeout, .remoteConnectionClosed,
        .connectTimeout, .getConnectionFromPoolTimeout, .tlsHandshakeTimeout,
    ]

    /// Whether `error` is a transient transport failure worth retrying. Auth, not-found,
    /// bad-request and cancellation are deliberately excluded so we don't pointlessly retry
    /// (or mask) genuinely fatal errors.
    /// - Parameter error: The failure to classify.
    /// - Returns: `true` when a retry could plausibly succeed.
    static func isTransient(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        if let aws = error as? AWSErrorType {
            // A 400 the AWS SDKs retry as well: the request body stalled long enough that the
            // server gave up on it — the very congestion long uploads are built to ride out.
            if transientErrorCodes.contains(aws.errorCode) { return true }
            if let code = aws.context?.responseCode.code { return code >= 500 || code == 429 }
        }
        // A failure reported after the request was accepted (see `ErrorInSuccessMiddleware`).
        if error is S3BodyError { return true }
        if let http = error as? HTTPClientError { return transientHTTPClientErrors.contains(http) }
        if let channel = error as? ChannelError {
            return channel == .ioOnClosedChannel || channel == .alreadyClosed
        }
        // A connection closed mid-response (often `.invalidEOFState`): a stale keep-alive
        // socket, or a body the far end cut off. Retrying just gets a fresh connection.
        if error is HTTPParserError { return true }
        // Socket-level failures: resets, broken pipes, and connections that couldn't be made.
        return error is IOError || error is NIOConnectionError
    }

    /// Whether a file upload that has exhausted retries should be SKIPPED (and the rest of a
    /// folder continue) rather than ABORTING the whole batch. Skippable only when the failure
    /// is clearly specific to that one file and the connection/credentials are otherwise
    /// fine: a local read problem, or an explicit object-level rejection. Anything ambiguous
    /// — auth, connectivity, server, or unknown — is fatal, so a bad key/network/credential
    /// aborts everything. Defaults to fatal when it can't tell.
    /// - Parameter error: The upload failure to classify.
    /// - Returns: `true` when only the one file should be skipped.
    static func isSkippableUploadError(_ error: Error) -> Bool {
        if error is CancellationError { return false }

        // Couldn't read the local source file — only this file is affected.
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain || nsError.domain == NSPOSIXErrorDomain {
            return true
        }

        // Explicit object-level rejections the server gives for one key; the rest
        // of the batch can still upload.
        if let aws = error as? AWSErrorType {
            switch aws.errorCode {
            case "EntityTooLarge", "KeyTooLongError", "InvalidArgument",
                 "MetadataTooLarge", "InvalidStorageClass":
                return true
            default:
                return false // AccessDenied, auth, NoSuchBucket, 5xx, throttling, …
            }
        }

        return false // URL/transport/unknown errors → fatal (abort the batch)
    }

    /// Runs `operation`, retrying transient transport failures (timeouts, dropped or reset
    /// connections, 5xx/throttling) with exponential backoff, up to `maxAttempts`.
    ///
    /// Broader than Soto's built-in retry, which covers only `remoteConnectionClosed` + 5xx/429:
    /// this also recovers a `deadlineExceeded`/`readTimeout`/reset on a single part of a large
    /// multi-part transfer.
    /// - Parameters:
    ///   - label: A short operation label for retry log lines.
    ///   - maxAttempts: The maximum attempts before the failure propagates.
    ///   - logger: The logger retries are announced on.
    ///   - operation: The work to run and retry.
    /// - Returns: The value produced by `operation`.
    /// - Throws: The last failure once the budget is spent or it isn't transient.
    static func run<T>(
        _ label: String,
        maxAttempts: Int = defaultMaxAttempts,
        logger: Logger,
        operation: () async throws -> T
    ) async throws -> T {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                return try await operation()
            } catch {
                attempt += 1
                try await backoffOrThrow(error, attempt: attempt, maxAttempts: maxAttempts, label: label, logger: logger)
            }
        }
    }

    /// Sleeps before the next retry, or rethrows when the failure isn't worth retrying —
    /// when the attempt budget is spent, the task is cancelled, or the error isn't a
    /// transient transport failure. Otherwise logs and sleeps with exponential backoff
    /// (1, 2, 4, 8, 8… seconds).
    /// - Parameters:
    ///   - error: The failure from the latest attempt.
    ///   - attempt: The number of attempts made so far (1-based).
    ///   - maxAttempts: The maximum attempts allowed before giving up.
    ///   - label: A short operation label for the log line.
    ///   - note: The reason phrase appended to the log line before the delay.
    ///   - logger: The logger the delay is announced on.
    /// - Throws: `error` when the budget is spent, the task is cancelled, or the failure is
    ///   not transient.
    static func backoffOrThrow(
        _ error: Error, attempt: Int, maxAttempts: Int, label: String,
        note: String = "retrying", logger: Logger
    ) async throws {
        guard attempt < maxAttempts, !Task.isCancelled, isTransient(error) else { throw error }
        let seconds = min(8, 1 << (attempt - 1)) // 1, 2, 4, 8, 8…
        logger.warning(
            "\(label) failed (attempt \(attempt)/\(maxAttempts)): \(String(describing: error)) — \(note) in \(seconds)s")
        try await Task.sleep(for: .seconds(seconds))
    }
}
