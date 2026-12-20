//
//  UnifiedLogHandler.swift
//  Windlass
//

import Logging
import os

/// A swift-log backend that writes to the unified log under the app's subsystem.
///
/// The service layer logs through swift-log because that is what Soto takes, so its own
/// diagnostics (retries, truncated listings, failed batch deletes) and whatever Soto reports
/// go through it. swift-log's default handler writes to stderr, which an app launched from
/// Finder doesn't surface anywhere; this puts those lines in Console next to every
/// `os.Logger` message.
nonisolated struct UnifiedLogHandler: LogHandler {
    var logLevel: Logging.Logger.Level = .info
    var metadata: Logging.Logger.Metadata = [:]

    private let logger: os.Logger

    /// - Parameter label: The swift-log label, used as the unified-log category.
    init(label: String) {
        logger = os.Logger(category: label)
    }

    subscript(metadataKey key: String) -> Logging.Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    func log(event: LogEvent) {
        var text = event.message.description
        let merged = metadata.merging(event.metadata ?? [:]) { $1 }
        if !merged.isEmpty {
            text += " " + merged.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        }
        if let error = event.error {
            text += " error=\(error)"
        }
        // Public, like the app's own `os.Logger` lines: the useful part is which bucket, key,
        // or request failed.
        logger.log(level: Self.osLogType(for: event.level), "\(text, privacy: .public)")
    }

    private static func osLogType(for level: Logging.Logger.Level) -> OSLogType {
        switch level {
        case .trace, .debug: .debug
        case .info: .info
        case .notice: .default
        case .warning, .error: .error
        case .critical: .fault
        }
    }
}
