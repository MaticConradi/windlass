//
//  AppIdentity.swift
//  Windlass
//

import os

/// The reverse-DNS identifier the app files its logs, Keychain items, and on-disk state under.
///
/// A constant rather than `Bundle.main.bundleIdentifier`: Keychain items and Application
/// Support data are keyed by it, so it must not drift if the bundle id ever does.
nonisolated enum AppIdentity {
    static let identifier = "si.conradi.Windlass"
}

extension Logger {
    /// A logger in the app's subsystem, so call sites spell out only their category.
    /// - Parameter category: The log category, e.g. "transfers".
    nonisolated init(category: String) {
        self.init(subsystem: AppIdentity.identifier, category: category)
    }
}
