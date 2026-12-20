//
//  ProvidersSettingsView.swift
//  Windlass
//

import SwiftUI

/// Settings → Providers: a searchable list of every known S3-compatible
/// provider, each toggleable to control whether it appears in the New
/// Connection picker. Hiding the long tail keeps that picker short.
struct ProvidersSettingsView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var searchText = ""

    private var filtered: [ProviderPreset] {
        let query = searchText.trimmed
        guard !query.isEmpty else { return ProviderPreset.all }
        return ProviderPreset.all.filter { $0.displayName.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        let settings = environment.settings
        // Counted over the catalog: the stored set can still name a provider that has since
        // been removed from it.
        let enabledCount = ProviderPreset.all.count { settings.enabledProviderIDs.contains($0.id) }

        VStack(spacing: 0) {
            searchBar

            Divider()

            List {
                ForEach(filtered) { preset in
                    Toggle(isOn: Binding(
                        get: { settings.enabledProviderIDs.contains(preset.id) },
                        set: { settings.setProvider(preset.id, enabled: $0) }
                    )) {
                        Label {
                            Text(preset.displayName)
                        } icon: {
                            Image(systemName: preset.symbolName)
                                .foregroundStyle(.tint)
                        }
                    }
                }
                if filtered.isEmpty {
                    Text("No providers match “\(searchText)”.")
                        .foregroundStyle(.secondary)
                }
            }
            .listStyle(.inset)

            Divider()

            HStack {
                Text("\(enabledCount) of \(ProviderPreset.all.count) shown in the picker")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Enable All") { settings.enableAllProviders() }
                Button("Reset to Defaults") { settings.resetProvidersToDefaults() }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(width: 520, height: 560)
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search providers", text: $searchText)
                .textFieldStyle(.plain)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

#Preview {
    ProvidersSettingsView()
        .environment(AppEnvironment())
}