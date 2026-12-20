//
//  ConnectionEditorViewModel.swift
//  Windlass
//

import Foundation
import Observation

/// Drives the add/edit-connection sheet: form state, validation, and the
/// "Test Connection" action. Main-actor isolated (the project default).
///
/// For providers that support it, the connection can be an *aggregate* of several
/// region members (each with its own endpoint + credentials), edited as a list.
///
/// `Identifiable` (by object identity) so the sidebar can present its sheet from the model it
/// creates when the user asks to add or edit a connection — built once, rather than in the
/// sheet's content, which SwiftUI re-evaluates.
@Observable
final class ConnectionEditorViewModel: Identifiable {
    /// Whether the sheet creates a connection or edits an existing one.
    enum Mode {
        case create
        case edit(Connection)
    }

    enum TestState: Equatable {
        case idle
        case testing
        case success
        case failure(String)
    }

    // A test's result vouches for the values it was run with, so editing any of them drops it
    // (see `invalidateTest`) — except the name, which no request depends on.

    var draft: Connection {
        didSet {
            var renamed = oldValue
            renamed.name = draft.name
            if renamed != draft { invalidateTests() }
        }
    }
    var credentials: Credentials {
        didSet { if credentials != oldValue { invalidateTest() } }
    }
    var useSessionToken: Bool {
        didSet { if useSessionToken != oldValue { invalidateTest() } }
    }
    var testState: TestState = .idle
    var saveError: String?

    // Aggregate mode
    var useAggregate: Bool
    var members: [ConnectionMember] {
        didSet {
            for member in members where !oldValue.contains(member) { invalidateMemberTest(member.id) }
        }
    }
    var memberCredentials: [UUID: Credentials] {
        didSet {
            for (id, credentials) in memberCredentials where oldValue[id] != credentials {
                invalidateMemberTest(id)
            }
        }
    }
    var memberTests: [UUID: TestState] = [:]

    let isEditing: Bool

    private let store: ConnectionStore
    private let s3: S3Service
    private let settings: AppSettings
    /// Invoked with the connection once it is saved, so whatever is using it can catch up.
    private let onSave: (Connection) -> Void

    @ObservationIgnored private var testTask: Task<Void, Never>?
    @ObservationIgnored private var memberTestTasks: [UUID: Task<Void, Never>] = [:]

    init(mode: Mode, store: ConnectionStore, s3: S3Service, settings: AppSettings,
         onSave: @escaping (Connection) -> Void) {
        self.store = store
        self.s3 = s3
        self.settings = settings
        self.onSave = onSave

        let resolvedDraft: Connection
        let resolvedCredentials: Credentials
        var resolvedMembers: [ConnectionMember] = []
        var resolvedMemberCredentials: [UUID: Credentials] = [:]
        switch mode {
        case .create:
            resolvedDraft = Connection(name: "", preset: .aws)
            resolvedCredentials = .empty
            self.isEditing = false
        case .edit(let connection):
            resolvedDraft = connection
            resolvedCredentials = store.storedCredentials(for: connection) ?? .empty
            self.isEditing = true
            resolvedMembers = connection.members ?? []
            for member in resolvedMembers {
                resolvedMemberCredentials[member.id] = store.storedCredentials(forMember: member) ?? .empty
            }
        }

        self.draft = resolvedDraft
        self.credentials = resolvedCredentials
        self.useSessionToken = (resolvedCredentials.sessionToken?.isEmpty == false)
        self.members = resolvedMembers
        self.memberCredentials = resolvedMemberCredentials
        self.useAggregate = resolvedDraft.isAggregate
    }

    // MARK: Validation

    /// Whether aggregate mode is both supported and switched on.
    var isAggregateActive: Bool { draft.preset.supportsAggregate && useAggregate }

    var canSave: Bool {
        guard !draft.name.trimmed.isEmpty else { return false }
        if isAggregateActive {
            return !members.isEmpty && members.allSatisfy(memberIsComplete)
        }
        return draft.isResolvable && credentials.isComplete
    }

    var canTest: Bool {
        !isAggregateActive && draft.isResolvable && credentials.isComplete && testState != .testing
    }

    /// Whether a member has the endpoint fields and credentials it needs.
    func memberIsComplete(_ member: ConnectionMember) -> Bool {
        member.isResolvable(parent: draft) && (memberCredentials[member.id]?.isComplete ?? false)
    }

    func memberCanTest(_ member: ConnectionMember) -> Bool {
        memberIsComplete(member) && memberTests[member.id] != .testing
    }

    /// Providers offered in the picker: those enabled in Settings, plus the
    /// draft's current provider so editing a connection whose provider was later
    /// hidden still shows it.
    var availableProviders: [ProviderPreset] {
        let enabled = settings.enabledProviderIDs
        let currentID = draft.preset.id
        return ProviderPreset.all.filter { enabled.contains($0.id) || $0.id == currentID }
    }

    // MARK: Preset / aggregate changes

    /// Re-applies preset-derived defaults when the provider changes.
    func presetChanged() {
        draft.region = draft.preset.defaultRegion
        draft.addressing = draft.preset.defaultAddressing
        if !draft.preset.requiresAccountID { draft.accountID = nil }
        if !draft.preset.requiresCustomHost { draft.customHost = nil }
        if !draft.preset.supportsAggregate { useAggregate = false }
    }

    /// Seeds a first member when aggregate mode is switched on.
    func aggregateChanged() {
        if useAggregate && members.isEmpty { addMember() }
        testState = .idle
    }

    // MARK: Member mutations

    func addMember() {
        let member = ConnectionMember(region: draft.preset.defaultRegion)
        members.append(member)
        memberCredentials[member.id] = .empty
    }

    func removeMember(_ id: UUID) {
        members.removeAll { $0.id == id }
        memberCredentials[id] = nil
        memberTests[id] = nil
    }

    // MARK: Actions

    /// Starts a connection test, superseding any in-flight one.
    func startTest() {
        testTask?.cancel()
        testTask = Task { await test() }
    }

    func startMemberTest(_ member: ConnectionMember) {
        memberTestTasks[member.id]?.cancel()
        memberTestTasks[member.id] = Task { await testMember(member) }
    }

    /// Cancels any in-flight connection tests, single-endpoint and per-member.
    func cancelTests() {
        testTask?.cancel()
        memberTestTasks.values.forEach { $0.cancel() }
        memberTestTasks.removeAll()
    }

    private func test() async {
        testState = .testing
        let result = await Self.outcome { [s3, draft, credentials = resolvedCredentials()] in
            try await s3.testConnection(draft, credentials: credentials)
        }
        // A test cancelled by an edit, a newer test, or the sheet closing has nothing current
        // to report — whatever cancelled it has already settled the state.
        guard !Task.isCancelled else { return }
        testState = result
    }

    private func testMember(_ member: ConnectionMember) async {
        memberTests[member.id] = .testing
        let result = await Self.outcome { [s3, connection = member.asConnection(parent: draft),
                                           credentials = resolvedMemberCredentials(member.id)] in
            try await s3.testConnection(connection, credentials: credentials)
        }
        guard !Task.isCancelled else { return }
        memberTests[member.id] = result
    }

    /// How a connection test went: `.success`, or `.failure` with the reason.
    private static func outcome(of test: () async throws -> Void) async -> TestState {
        do {
            try await test()
            return .success
        } catch {
            return .failure(S3Error.message(for: error))
        }
    }

    /// Drops the single-endpoint test's result — cancelling the test if it's still running —
    /// once a value it was run with has changed.
    private func invalidateTest() {
        testTask?.cancel()
        testTask = nil
        if testState != .idle { testState = .idle }
    }

    /// Drops member `id`'s test result, cancelling the test if it's still running.
    private func invalidateMemberTest(_ id: UUID) {
        memberTestTasks.removeValue(forKey: id)?.cancel()
        if memberTests[id] != nil { memberTests[id] = nil }
    }

    /// Drops every test result: the members inherit the parent connection's provider and
    /// addressing, so a change to it reaches them too.
    private func invalidateTests() {
        invalidateTest()
        for id in Set(memberTests.keys).union(memberTestTasks.keys) { invalidateMemberTest(id) }
    }

    /// Saves the connection (and its credentials). Returns whether it succeeded.
    func save() -> Bool {
        var connection = draft
        connection.name = connection.name.trimmed
        do {
            if isAggregateActive {
                connection.members = members
                connection.defaultBucket = nil // aggregate connections land on the union
                let creds = Dictionary(uniqueKeysWithValues:
                    members.map { ($0.id, resolvedMemberCredentials($0.id)) })
                try store.update(connection, credentials: nil, memberCredentials: creds)
            } else {
                connection.members = nil
                try store.update(connection, credentials: resolvedCredentials())
            }
            onSave(connection)
            return true
        } catch {
            saveError = S3Error.message(for: error)
            return false
        }
    }

    private func resolvedCredentials() -> Credentials {
        var creds = credentials
        if !useSessionToken { creds.sessionToken = nil }
        return creds.trimmed
    }

    private func resolvedMemberCredentials(_ id: UUID) -> Credentials {
        memberCredentials[id, default: .empty].trimmed
    }
}
