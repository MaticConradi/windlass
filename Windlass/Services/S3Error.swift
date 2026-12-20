//
//  S3Error.swift
//  Windlass
//

import AsyncHTTPClient
import Foundation
import NIOCore
import NIOPosix
import SotoS3

/// App-facing error with friendly messaging, mapped from Soto / transport / URL errors.
nonisolated enum S3Error: Error, LocalizedError, Sendable {
    case notConnected
    case accessDenied
    case noSuchBucket
    case noSuchKey
    case endpointUnreachable
    case wrongRegion(String)
    case invalidConfiguration(String)
    /// A listing needed in full came back truncated, so the operation named by `operation`
    /// (e.g. "delete “Photos”") was not attempted.
    case partialListing(operation: String)
    /// The provider accepted a `createMultipartUpload` but returned no upload id.
    case multipartUploadFailedToStart
    /// The provider returned no ETag for part `part` of the object at `key`, so the multipart
    /// upload can't be completed.
    case missingPartETag(part: Int, key: String)
    /// A batch delete returned `count` per-object failures, described by `detail`.
    case deleteFailed(count: Int, detail: String)
    /// The object was replaced while a resumed download or a multipart copy was reading it: the
    /// provider refused the version the request named, or served a different one.
    case objectChanged
    case underlying(String)

    var errorDescription: String? {
        switch self {
        case .notConnected:
            "Not connected to a bucket."
        case .accessDenied:
            "Access denied — check your access key, secret, and the key's permissions."
        case .noSuchBucket:
            "That bucket doesn't exist or isn't visible to these credentials."
        case .noSuchKey:
            "That object no longer exists."
        case .endpointUnreachable:
            "Couldn't reach the endpoint. Check the host, port, and HTTPS setting."
        case .wrongRegion(let detail):
            detail
        case .invalidConfiguration(let message):
            message
        case .partialListing(let operation):
            "Couldn't list everything to \(operation) — the provider returned a partial listing, so nothing was changed."
        case .multipartUploadFailedToStart:
            "Couldn’t start the multipart upload."
        case .missingPartETag(let part, let key):
            "The storage provider returned no ETag for part \(part) of “\(key)”."
        case .deleteFailed(let count, let detail):
            "Couldn’t delete \(Formatters.count(count, "object")):\n\(detail)"
        case .objectChanged:
            "The object was replaced while it was being read, so the transfer stopped rather than mix two versions. Try again."
        case .underlying(let message):
            message
        }
    }

    /// A user-facing message for any error, mapped through `S3Error` so that
    /// non-`LocalizedError` failures (raw decoding, Soto/NIO transport errors) still
    /// read well.
    /// - Parameter error: The error to describe.
    /// - Returns: A human-readable description of `error`.
    static func message(for error: Error) -> String {
        from(error).errorDescription ?? error.localizedDescription
    }

    /// The `S3Error` for `error`, or `error` unchanged when it is a `CancellationError`.
    ///
    /// A cancellation is passed through rather than mapped: a cancelled operation isn't a
    /// failed one, so callers can still tell the two apart with `catch is CancellationError`
    /// and a user's own cancel never reads as a red failure.
    /// - Parameter error: The error to propagate.
    /// - Returns: `error` itself for a `CancellationError`, otherwise its `S3Error`.
    static func propagating(_ error: Error) -> Error {
        error is CancellationError ? error : from(error)
    }

    /// Classifies an arbitrary error into a user-facing `S3Error`, extracting the
    /// real AWS error code/message (Soto's `S3ErrorType` otherwise bridges to a
    /// useless "error 1").
    /// - Parameter error: The error to classify.
    /// - Returns: The `S3Error` case that best represents `error`.
    static func from(_ error: Error) -> S3Error {
        if let s3 = error as? S3Error { return s3 }

        if let urlError = error as? URLError {
            switch urlError.code {
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                 .notConnectedToInternet, .timedOut, .networkConnectionLost,
                 .secureConnectionFailed, .serverCertificateUntrusted,
                 .serverCertificateHasBadDate, .cannotLoadFromNetwork:
                return .endpointUnreachable
            default:
                return .underlying(urlError.localizedDescription)
            }
        }

        if let aws = error as? AWSErrorType {
            return classify(
                code: aws.errorCode,
                message: aws.context?.message,
                fields: aws.context?.additionalFields ?? [:]
            )
        }

        if let body = error as? S3BodyError {
            return classify(code: body.code, message: body.message, fields: [:])
        }

        if isConnectionFailure(error) { return .endpointUnreachable }
        return .underlying(error.localizedDescription)
    }

    /// The `errno`s that mean a connection to the endpoint couldn't be made or was dropped.
    private static let connectionFailureErrnos: Set<CInt> = [
        ECONNREFUSED, ECONNRESET, EHOSTUNREACH, EHOSTDOWN, ENETUNREACH, ENETDOWN, ETIMEDOUT,
    ]

    /// Whether `error` means the endpoint couldn't be reached: the connection was refused,
    /// reset, timed out, or never established.
    /// - Parameter error: A transport error from the NIO / AsyncHTTPClient stack.
    /// - Returns: `true` for a connection failure.
    private static func isConnectionFailure(_ error: Error) -> Bool {
        if error is NIOConnectionError { return true }
        if let io = error as? IOError { return connectionFailureErrnos.contains(io.errnoCode) }
        if let http = error as? HTTPClientError { return http == .connectTimeout }
        return false
    }

    private static func classify(code: String, message: String?, fields: [String: String]) -> S3Error {
        var detail = message ?? ""
        if let region = fields["Region"], !region.isEmpty {
            detail += detail.isEmpty ? "Bucket region: \(region)." : " (region: \(region))"
        } else if let endpoint = fields["Endpoint"], !endpoint.isEmpty {
            detail += detail.isEmpty ? "Use endpoint: \(endpoint)." : " (endpoint: \(endpoint))"
        }

        switch code {
        case "AccessDenied", "SignatureDoesNotMatch", "InvalidAccessKeyId",
             "AccountProblem", "AllAccessDisabled", "Forbidden":
            return .accessDenied
        case "NoSuchBucket":
            return .noSuchBucket
        case "NoSuchKey", "NoSuchUpload":
            return .noSuchKey
        case "PreconditionFailed":
            // Only sent where a request pins the version it started reading.
            return .objectChanged
        case "PermanentRedirect", "AuthorizationHeaderMalformed",
             "IllegalLocationConstraintException", "BadRequest":
            let suffix = detail.isEmpty ? "Update the connection's region to match the bucket." : detail
            return .wrongRegion("Wrong region for this bucket. \(suffix)")
        default:
            if !detail.isEmpty { return .underlying("\(code): \(detail)") }
            return .underlying(code.isEmpty ? "S3 returned an unspecified error." : code)
        }
    }
}
