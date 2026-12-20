//
//  BucketRegionProbe.swift
//  Windlass
//

import Foundation

/// Detects a bucket's region via an unsigned `HEAD` to the bucket, reading the
/// `x-amz-bucket-region` response header that S3-compatible providers return
/// (even on 3xx/4xx). Redirects are disabled so a cross-region response's header
/// isn't lost by following the redirect to a mis-signed hop.
///
/// Uses `URLSession` (not Soto) deliberately: it needs no request signing, and
/// disabling redirects here is trivial.
nonisolated enum BucketRegionProbe {
    /// The one session every probe goes through: ephemeral, and refusing redirects.
    private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirectDelegate(),
                                            delegateQueue: nil)

    /// The region `bucket` reports via its `x-amz-bucket-region` header.
    /// - Parameters:
    ///   - bucket: The bucket to probe.
    ///   - connection: The connection whose endpoint the probe is addressed to.
    /// - Returns: The region code, or `nil` when the endpoint can't be built, the request
    ///   fails, or the header is absent — the caller falls back to the configured region.
    static func region(forBucket bucket: String, connection: Connection) async -> String? {
        guard let url = probeURL(forBucket: bucket, connection: connection) else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 12

        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              let region = http.value(forHTTPHeaderField: "x-amz-bucket-region"),
              !region.isEmpty
        else { return nil }
        return region
    }

    /// Path-style bucket URL at the connection's base endpoint (AWS derives one
    /// from the signing region). Path-style avoids per-bucket DNS quirks.
    private static func probeURL(forBucket bucket: String, connection: Connection) -> URL? {
        let base = connection.resolvedEndpoint ?? "https://s3.\(connection.signingRegion).amazonaws.com"
        let trimmed = base.hasSuffix("/") ? String(base.dropLast()) : base
        let encoded = bucket.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? bucket
        return URL(string: "\(trimmed)/\(encoded)")
    }
}

/// Session delegate that refuses HTTP redirects so the original (region-bearing)
/// response is surfaced. `nonisolated` because URLSession invokes it off-main.
/// Uses the completion-handler delegate variant (the `async` ObjC thunk crashes
/// the current SILGen).
private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
