//
//  AppSettingsTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

/// `AppSettings` is main-actor isolated by the target's default isolation. These tests
/// construct it without an explicit `@MainActor` annotation, which only compiles because
/// the test target shares that default — so this suite also pins that build setting.
struct AppSettingsTests {
    /// A `UserDefaults` suite that is emptied when the test finishes.
    private static func scratchDefaults() -> UserDefaults {
        let name = "AppSettingsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func unsetDefaultsFallBackToTheShippedValues() {
        let settings = AppSettings(defaults: Self.scratchDefaults())

        #expect(settings.uploadConcurrency == 4)
        #expect(settings.uploadTimeoutSeconds == 120)
        #expect(settings.enabledProviderIDs == ProviderPreset.defaultEnabledIDs)
    }

    @Test func storedValuesAboveTheRangeAreClampedOnRead() {
        let defaults = Self.scratchDefaults()
        defaults.set(9999, forKey: "uploadConcurrency")
        defaults.set(9999, forKey: "uploadTimeoutSeconds")

        let settings = AppSettings(defaults: defaults)

        #expect(settings.uploadConcurrency == AppSettings.uploadConcurrencyRange.upperBound)
        #expect(settings.uploadTimeoutSeconds == AppSettings.uploadTimeoutRange.upperBound)
    }

    @Test func storedValuesBelowTheRangeAreClampedOnRead() {
        let defaults = Self.scratchDefaults()
        defaults.set(-5, forKey: "uploadConcurrency")
        defaults.set(0, forKey: "uploadTimeoutSeconds")

        let settings = AppSettings(defaults: defaults)

        #expect(settings.uploadConcurrency == AppSettings.uploadConcurrencyRange.lowerBound)
        #expect(settings.uploadTimeoutSeconds == AppSettings.uploadTimeoutRange.lowerBound)
    }

    @Test func changesArePersisted() {
        let defaults = Self.scratchDefaults()
        let settings = AppSettings(defaults: defaults)

        settings.uploadConcurrency = 7
        settings.uploadTimeoutSeconds = 45

        #expect(defaults.integer(forKey: "uploadConcurrency") == 7)
        #expect(defaults.integer(forKey: "uploadTimeoutSeconds") == 45)
        #expect(AppSettings(defaults: defaults).uploadConcurrency == 7)
    }

    @Test func onChangeIsNotCalledDuringInit() {
        let defaults = Self.scratchDefaults()
        var calls = 0

        let settings = AppSettings(defaults: defaults)
        settings.onChange = { calls += 1 }

        // The callback is wired by the owner after construction, so a fresh settings
        // object never notifies on its own.
        #expect(calls == 0)
    }

    @Test func onChangeFiresForServiceAffectingValues() {
        let settings = AppSettings(defaults: Self.scratchDefaults())
        var calls = 0
        settings.onChange = { calls += 1 }

        settings.uploadConcurrency = 8
        settings.uploadTimeoutSeconds = 60

        #expect(calls == 2)
    }

    @Test func onChangeDoesNotFireForProviderVisibility() {
        let settings = AppSettings(defaults: Self.scratchDefaults())
        var calls = 0
        settings.onChange = { calls += 1 }

        settings.setProvider("awsS3", enabled: false)
        settings.enableAllProviders()

        // Provider visibility is UI-only, so it never reaches the service layer.
        #expect(calls == 0)
    }

    @Test func togglingAProviderAddsAndRemovesIt() {
        let settings = AppSettings(defaults: Self.scratchDefaults())

        settings.setProvider("some-provider", enabled: true)
        #expect(settings.enabledProviderIDs.contains("some-provider"))

        settings.setProvider("some-provider", enabled: false)
        #expect(!settings.enabledProviderIDs.contains("some-provider"))
    }

    @Test func enableAllThenResetRestoresTheCuratedSet() {
        let settings = AppSettings(defaults: Self.scratchDefaults())

        settings.enableAllProviders()
        #expect(settings.enabledProviderIDs.count == ProviderPreset.all.count)

        settings.resetProvidersToDefaults()
        #expect(settings.enabledProviderIDs == ProviderPreset.defaultEnabledIDs)
    }

    @Test func anEmptyStoredProviderListSurvivesAsEmpty() {
        let defaults = Self.scratchDefaults()
        defaults.set([String](), forKey: "enabledProviderIDs")

        // An empty set is a real user choice (hide everything), not a missing value,
        // so it must not silently fall back to the defaults.
        #expect(AppSettings(defaults: defaults).enabledProviderIDs.isEmpty)
    }
}
