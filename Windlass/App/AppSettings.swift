//
//  AppSettings.swift
//  Windlass
//

import Foundation
import Observation

/// User-configurable preferences, persisted in `UserDefaults`.
@Observable
final class AppSettings {
    static let uploadConcurrencyRange = 1...16
    static let uploadTimeoutRange = 30...600

    /// Max simultaneous upload requests (large-file parts and small-file puts).
    var uploadConcurrency: Int {
        didSet {
            defaults.set(uploadConcurrency, forKey: Keys.uploadConcurrency)
            onChange?()
        }
    }

    /// Per-request upload timeout, in seconds, before a part is retried.
    var uploadTimeoutSeconds: Int {
        didSet {
            defaults.set(uploadTimeoutSeconds, forKey: Keys.uploadTimeoutSeconds)
            onChange?()
        }
    }

    /// Provider ids shown in the New Connection picker. Defaults to a curated
    /// popular set; the rest are installed but hidden until enabled in
    /// Settings → Providers. UI-only, so this doesn't notify the service layer.
    var enabledProviderIDs: Set<String> {
        didSet { defaults.set(Array(enabledProviderIDs), forKey: Keys.enabledProviders) }
    }

    /// Toggles a single provider's visibility.
    func setProvider(_ id: String, enabled: Bool) {
        if enabled {
            enabledProviderIDs.insert(id)
        } else {
            enabledProviderIDs.remove(id)
        }
    }

    /// Shows every known provider in the picker.
    func enableAllProviders() {
        enabledProviderIDs = Set(ProviderPreset.all.map(\.id))
    }

    /// Restores the curated default set of visible providers.
    func resetProvidersToDefaults() {
        enabledProviderIDs = ProviderPreset.defaultEnabledIDs
    }

    /// Invoked after an upload-tuning value — the ones the service layer needs — changes. Not
    /// observed, and not called during `init`.
    @ObservationIgnored var onChange: (() -> Void)?

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let storedConcurrency = defaults.object(forKey: Keys.uploadConcurrency) as? Int
        let storedTimeout = defaults.object(forKey: Keys.uploadTimeoutSeconds) as? Int
        // Clamp on read so a stale/tampered default can't push the service out of
        // a sane range; the UI controls keep live edits in range.
        uploadConcurrency = Self.clamp(storedConcurrency ?? S3Service.defaultUploadConcurrency,
                                       to: Self.uploadConcurrencyRange)
        uploadTimeoutSeconds = Self.clamp(storedTimeout ?? S3Service.defaultUploadTimeoutSeconds,
                                          to: Self.uploadTimeoutRange)

        let storedProviders = defaults.object(forKey: Keys.enabledProviders) as? [String]
        enabledProviderIDs = storedProviders.map(Set.init) ?? ProviderPreset.defaultEnabledIDs
    }

    private enum Keys {
        static let uploadConcurrency = "uploadConcurrency"
        static let uploadTimeoutSeconds = "uploadTimeoutSeconds"
        static let enabledProviders = "enabledProviderIDs"
    }

    private static func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
        min(range.upperBound, max(range.lowerBound, value))
    }
}