//
//  S3ServiceFactory.swift
//  Windlass
//

import AsyncHTTPClient
import Foundation
import NIOCore
import SotoS3

/// Builds Soto `S3` clients for a connection. This is the single place that
/// translates our provider model into Soto configuration, so any future Soto
/// API drift (option names, addressing) is contained here.
nonisolated enum S3ServiceFactory {
    /// Concurrent connections allowed per host. Raised from the default (8) so
    /// many parallel small-file uploads aren't bottlenecked at the transport.
    private static let connectionsPerHost = 32

    /// An `AWSClient` + its `S3` service + the `HTTPClient` backing it. The caller
    /// owns the lifecycle and MUST `shutDown()` before releasing it (Soto /
    /// AsyncHTTPClient assert otherwise).
    struct Built: Sendable {
        let client: AWSClient
        let s3: S3
        let httpClient: HTTPClient

        /// Shuts down the AWS client and then its HTTP client. Best effort — shutdown
        /// errors are ignored so app termination and pool cleanup always proceed.
        func shutDown() async {
            try? await client.shutdown()
            try? await httpClient.shutdown()
        }
    }

    /// Builds a Soto client set for `connection`, signed with `credentials`.
    /// - Parameters:
    ///   - connection: The connection to build a client for.
    ///   - credentials: The access key and secret to sign requests with.
    /// - Returns: The client, service, and HTTP client — the caller owns their lifecycle and
    ///   must `shutDown()` the result before releasing it.
    /// - Throws: `S3Error.invalidConfiguration` when `connection` is missing a required
    ///   endpoint field, or when `credentials` are incomplete.
    static func make(connection: Connection, credentials: Credentials) throws -> Built {
        guard connection.isResolvable else {
            throw S3Error.invalidConfiguration(
                "This connection is missing a required field (region, account ID, or host)."
            )
        }
        guard credentials.isComplete else {
            throw S3Error.invalidConfiguration("Enter an access key ID and secret access key.")
        }

        var configuration = HTTPClient.Configuration()
        configuration.connectionPool.concurrentHTTP1ConnectionsPerHostSoftLimit = connectionsPerHost
        let httpClient = HTTPClient(eventLoopGroupProvider: .singleton, configuration: configuration)

        // Trimmed to match `Credentials.isComplete`, which validates the trimmed
        // secret. Untrimmed, a pasted trailing newline passes validation and then
        // fails signing as `SignatureDoesNotMatch` — surfaced to the user as a
        // permissions problem rather than a whitespace one.
        let signing = credentials.trimmed
        let client = AWSClient(
            credentialProvider: .static(
                accessKeyId: signing.accessKeyID,
                secretAccessKey: signing.secretAccessKey,
                sessionToken: signing.sessionToken
            ),
            httpClient: httpClient
        )
        return Built(
            client: client,
            s3: service(client: client, connection: connection, regionOverride: nil),
            httpClient: httpClient
        )
    }

    /// Builds an `S3` service for an existing client, optionally overriding the
    /// region (used for AWS per-bucket region routing). Cheap — reuses the client.
    static func service(client: AWSClient, connection: Connection, regionOverride: String?) -> S3 {
        var options: AWSServiceConfig.Options = []
        // Soto defaults to path-style for custom endpoints; opt into virtual-host
        // when the connection asks for it (and for AWS, where it's the norm).
        if connection.addressing == .virtualHosted {
            options.insert(.s3ForceVirtualHost)
        }
        // R2 / MinIO and similar often reject AWS chunked-upload signing and the
        // Expect: 100-continue handshake.
        if connection.preset.disablesAdditionalChecksums {
            options.insert(.s3DisableChunkedUploads)
        }
        if connection.preset.disables100Continue {
            options.insert(.s3Disable100Continue)
        }

        // The SigV4 signing region and the region/location used to *template* the
        // endpoint host can differ (Synology C2 signs as us-east-1 but its host
        // carries the location). Per-bucket routing overrides both with a detected
        // region — only for multi-region providers where the two coincide.
        let signingRegion = regionOverride ?? connection.signingRegion
        let endpointRegion = regionOverride ?? connection.region
        // Recompute the endpoint so region-templated providers (Wasabi
        // `s3.<region>.wasabisys.com`, B2, …) target the correct host, not just
        // sign for it. AWS returns nil here and lets Soto derive it.
        let endpoint = connection.preset.endpoint(
            region: endpointRegion,
            accountID: connection.accountID,
            customHost: connection.customHost,
            useTLS: connection.useTLS
        )
        return S3(
            client: client,
            region: Region(rawValue: signingRegion),
            endpoint: endpoint,
            middleware: AWSMiddlewareStack {
                UserMetadataHeaderMiddleware()
                ErrorInSuccessMiddleware()
            },
            options: options
        )
    }
}

/// Lowercases the names of `x-amz-meta-*` response headers before Soto decodes them.
///
/// Soto (7.14) picks an object's user metadata out of a response with a case-sensitive prefix
/// match, though HTTP header names are case-insensitive. AWS sends the names in lowercase, but
/// servers written in Go — MinIO, rclone — capitalize them (`X-Amz-Meta-Camera`), and Soto then
/// finds no metadata at all: the inspector shows none, and a copy between providers drops it.
/// Lowercasing the whole name lowercases the key too, the way AWS reports keys.
nonisolated struct UserMetadataHeaderMiddleware: AWSMiddlewareProtocol {
    func handle(_ request: AWSHTTPRequest, context: AWSMiddlewareContext,
                next: AWSMiddlewareNextHandler) async throws -> AWSHTTPResponse {
        var response = try await next(request, context)
        response.headers = Self.normalized(response.headers)
        return response
    }

    /// `headers` with every user-metadata name in lowercase, and the rest as they were.
    static func normalized(_ headers: HTTPHeaders) -> HTTPHeaders {
        HTTPHeaders(headers.map { header in
            let name = header.name.lowercased()
            return (name.hasPrefix("x-amz-meta-") ? name : header.name, header.value)
        })
    }
}

/// Surfaces the failure S3 reports in the body of a `200 OK`.
///
/// `CopyObject`, `UploadPartCopy`, and `CompleteMultipartUpload` answer 200 before their work is
/// done, so a failure partway through arrives as an `<Error>` document under a success status.
/// Soto (7.14) treats only a non-2xx status as a failure, and decodes that body as a result with
/// nothing in it — after which a move would delete sources that were never copied, and an upload
/// would report an object that doesn't exist. The AWS SDKs special-case these responses the same
/// way.
nonisolated struct ErrorInSuccessMiddleware: AWSMiddlewareProtocol {
    /// The operations S3 can answer this way. Their bodies are short XML documents, so reading
    /// one whole costs nothing.
    private static let operations: Set<String> = ["CopyObject", "UploadPartCopy", "CompleteMultipartUpload"]

    func handle(_ request: AWSHTTPRequest, context: AWSMiddlewareContext,
                next: AWSMiddlewareNextHandler) async throws -> AWSHTTPResponse {
        var response = try await next(request, context)
        guard Self.operations.contains(context.operation) else { return response }
        let body = try await response.body.collect(upTo: 1024 * 1024)
        if let error = Self.error(in: body) { throw error }
        // Put back what was read, for Soto to decode.
        response.body = AWSHTTPBody(buffer: body)
        return response
    }

    /// The failure a response body reports, if it is an `<Error>` document.
    /// - Parameter body: The response body.
    /// - Returns: The error, or `nil` for any other body — a result, or nothing at all.
    static func error(in body: ByteBuffer) -> S3BodyError? {
        // S3 may pad a long-running response with whitespace to keep the connection alive.
        let bytes = Data(body.readableBytesView.drop { $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D })
        guard let root = try? XMLDocument(data: bytes).rootElement(), root.name == "Error" else { return nil }
        return S3BodyError(code: root.elements(forName: "Code").first?.stringValue ?? "InternalError",
                           message: root.elements(forName: "Message").first?.stringValue)
    }
}

/// A failure S3 reported in the body of a `200 OK` (see `ErrorInSuccessMiddleware`).
///
/// It arrives after the request was accepted, so — as the AWS SDKs do — it counts as transient:
/// the same request can succeed when sent again.
nonisolated struct S3BodyError: Error, Equatable {
    /// The S3 error code, e.g. "InternalError" or "SlowDown".
    let code: String
    /// The provider's description of the failure, if it gave one.
    let message: String?
}
