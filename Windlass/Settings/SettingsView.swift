//
//  SettingsView.swift
//  Windlass
//

import SwiftUI

/// The app's preferences window (⌘,), organised into tabs: upload tuning and
/// the provider visibility list.
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
            ProvidersSettingsView()
                .tabItem { Label("Providers", systemImage: "cloud") }
        }
        .frame(width: 520)
    }
}

/// Upload tuning — the main lever for transfer reliability on slow or unstable
/// connections.
private struct GeneralSettingsView: View {
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        @Bindable var settings = environment.settings

        Form {
            Section("Uploads") {
                Stepper(value: $settings.uploadConcurrency, in: AppSettings.uploadConcurrencyRange) {
                    LabeledContent("Simultaneous uploads", value: "\(settings.uploadConcurrency)")
                }
                Text("How many file parts upload at once. On slow or unstable connections, fewer (2–4) avoids timeouts from splitting your bandwidth too thin; raise it on fast links for more throughput.")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                Stepper(value: $settings.uploadTimeoutSeconds, in: AppSettings.uploadTimeoutRange, step: 30) {
                    LabeledContent("Request timeout", value: "\(settings.uploadTimeoutSeconds) s")
                }
                Text("How long a single part may take before it's retried. Increase on very slow connections.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 320)
    }
}

#Preview {
    SettingsView()
        .environment(AppEnvironment())
}