//
//  ConnectionEditorView.swift
//  Windlass
//

import SwiftUI

/// Add / edit a connection. Shows provider-specific fields and a live
/// "Test Connection" action before saving. Providers that support it can be
/// configured as an aggregate of several region members.
struct ConnectionEditorView: View {
    /// Owned by the presenter, which creates it when the sheet is requested.
    @Bindable var model: ConnectionEditorViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $model.draft.name, prompt: Text("e.g. Production AWS"))
                    Picker("Provider", selection: $model.draft.preset) {
                        ForEach(model.availableProviders) { preset in
                            Label(preset.displayName, systemImage: preset.symbolName).tag(preset)
                        }
                    }
                    .onChange(of: model.draft.preset) { model.presetChanged() }

                    if model.draft.preset.supportsAggregate {
                        Toggle("Combine multiple regions into one connection", isOn: $model.useAggregate)
                            .onChange(of: model.useAggregate) { model.aggregateChanged() }
                    }
                }

                if model.isAggregateActive {
                    membersSection
                } else {
                    endpointSection
                    credentialsSection
                    optionsSection
                    Section { testRow }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(model.isEditing ? "Edit Connection" : "New Connection")
            .frame(minWidth: 460, minHeight: 520)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if model.save() { dismiss() }
                    }
                    .disabled(!model.canSave)
                }
            }
            .alert("Couldn't Save Connection", isPresented: .isPresent($model.saveError)) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.saveError ?? "")
            }
            .onDisappear { model.cancelTests() }
        }
    }

    // MARK: Endpoint section (provider-specific, single-endpoint mode)

    @ViewBuilder
    private var endpointSection: some View {
        let preset = model.draft.preset

        Section("Endpoint") {
            if preset.requiresAccountID {
                TextField("Account ID", text: $model.draft.accountID.orEmpty,
                          prompt: Text("Cloudflare account ID"))
            }

            if preset.requiresCustomHost {
                TextField(preset.hostFieldTitle, text: $model.draft.customHost.orEmpty,
                          prompt: Text(preset.hostPrompt))
                if let hint = preset.docHint {
                    Text(hint).font(.caption).foregroundStyle(.secondary)
                }
                if preset.allowsTransportOptions {
                    Toggle("Use HTTPS", isOn: $model.draft.useTLS)
                    Picker("Addressing", selection: $model.draft.addressing) {
                        ForEach(AddressingStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                }
            }

            regionRow

            if let endpoint = model.draft.resolvedEndpoint {
                LabeledContent("Resolved endpoint") {
                    Text(endpoint).font(.callout.monospaced()).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
    }

    /// The region row varies by how the provider treats region.
    @ViewBuilder
    private var regionRow: some View {
        let preset = model.draft.preset
        switch preset.regionMode {
        case .perBucketAuto:
            Label("Each bucket's region is detected automatically.", systemImage: "wand.and.stars")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .impliedByEndpoint:
            Label("Region is determined by your endpoint.", systemImage: "mappin.and.ellipse")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .fixed:
            LabeledContent("Region", value: model.draft.region ?? preset.defaultRegion ?? "auto")
        case .picker, .editable:
            regionField
        }
    }

    private var regionField: some View {
        let preset = model.draft.preset
        let info = preset.regionInfo(forCode: (model.draft.region ?? "").trimmed)

        return VStack(alignment: .leading, spacing: 3) {
            regionPickerRow(text: $model.draft.region.orEmpty, preset: preset)

            if let info {
                Label(info.locationDescription, systemImage: "mappin.and.ellipse")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// A region text field with an optional menu of the provider's suggested
    /// regions. Reused by the single-endpoint region field and member rows.
    private func regionPickerRow(text: Binding<String>, preset: ProviderPreset) -> some View {
        let grouped = Dictionary(grouping: preset.regions, by: { $0.continent })
        return HStack {
            TextField("Region", text: text, prompt: Text(preset.defaultRegion ?? "region"))
            if !preset.regions.isEmpty {
                Menu {
                    ForEach(RegionInfo.continentOrder, id: \.self) { continent in
                        if let regions = grouped[continent], !regions.isEmpty {
                            Section(continent) {
                                ForEach(regions) { region in
                                    Button(region.label) { text.wrappedValue = region.code }
                                }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "chevron.down")
                }
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
    }

    // MARK: Credentials / options (single-endpoint mode)

    @ViewBuilder
    private var credentialsSection: some View {
        Section("Credentials") {
            TextField("Access Key ID", text: $model.credentials.accessKeyID)
                .textContentType(.username)
            SecureField("Secret Access Key", text: $model.credentials.secretAccessKey)
            Toggle("Use session token", isOn: $model.useSessionToken)
            if model.useSessionToken {
                SecureField("Session Token", text: $model.credentials.sessionToken.orEmpty)
            }
        }
    }

    @ViewBuilder
    private var optionsSection: some View {
        Section("Options") {
            TextField("Default bucket (optional)", text: $model.draft.defaultBucket.orEmpty)
        }
    }

    // MARK: Members (aggregate mode)

    @ViewBuilder
    private var membersSection: some View {
        Section {
            Text("Each region has its own endpoint and access key. Buckets from every region appear together under this one connection.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }

        ForEach($model.members) { $member in
            memberSection($member)
        }

        Section {
            Button {
                model.addMember()
            } label: {
                Label("Add Region", systemImage: "plus")
            }
        }
    }

    @ViewBuilder
    private func memberSection(_ member: Binding<ConnectionMember>) -> some View {
        let preset = model.draft.preset
        let id = member.wrappedValue.id

        Section {
            if preset.requiresCustomHost {
                TextField(preset.hostFieldTitle, text: member.customHost.orEmpty,
                          prompt: Text(preset.hostPrompt))
            } else {
                regionPickerRow(text: member.region.orEmpty, preset: preset)
            }

            TextField("Access Key ID", text: memberCredentialBinding(id, \.accessKeyID))
                .textContentType(.username)
            SecureField("Secret Access Key", text: memberCredentialBinding(id, \.secretAccessKey))

            memberTestRow(member.wrappedValue)
        } header: {
            HStack {
                Text(member.wrappedValue.displayLabel(parent: model.draft) ?? "Region")
                Spacer()
                if model.members.count > 1 {
                    Button(role: .destructive) {
                        model.removeMember(id)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    private func memberCredentialBinding(
        _ id: UUID,
        _ keyPath: WritableKeyPath<Credentials, String>
    ) -> Binding<String> {
        Binding(
            get: { model.memberCredentials[id, default: .empty][keyPath: keyPath] },
            set: { model.memberCredentials[id, default: .empty][keyPath: keyPath] = $0 }
        )
    }

    @ViewBuilder
    private func memberTestRow(_ member: ConnectionMember) -> some View {
        ConnectionTestRow(title: "Test", state: model.memberTests[member.id] ?? .idle,
                          canTest: model.memberCanTest(member)) {
            model.startMemberTest(member)
        }
    }

    // MARK: Test connection row (single-endpoint mode)

    private var testRow: some View {
        ConnectionTestRow(title: "Test Connection", state: model.testState, canTest: model.canTest) {
            model.startTest()
        }
    }
}

/// A test button and its result label: idle/testing/connected/failed, shared by the
/// single-endpoint and per-member rows of the connection editor.
private struct ConnectionTestRow: View {
    let title: String
    let state: ConnectionEditorViewModel.TestState
    let canTest: Bool
    let onTest: () -> Void

    var body: some View {
        HStack {
            Button(action: onTest) {
                if state == .testing {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Testing…")
                    }
                } else {
                    Text(title)
                }
            }
            .disabled(!canTest)

            Spacer()

            switch state {
            case .idle, .testing:
                EmptyView()
            case .success:
                Label("Connected", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .failure(let message):
                Label(message, systemImage: "xmark.circle.fill")
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .help(message)
            }
        }
    }
}
