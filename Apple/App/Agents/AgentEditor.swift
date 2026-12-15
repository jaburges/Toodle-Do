import SwiftUI

struct MCPAgent: Decodable, Identifiable, Equatable {
    enum Role: String, CaseIterable, Codable {
        case off, read, suggest, write

        var explanation: String {
            switch self {
            case .off: "No access, including reads."
            case .read: "Read all ordinary tasks, lists and fields."
            case .suggest: "Read and propose changes. Nothing changes without your approval."
            case .write: "Read, propose and directly create or edit tasks and lists, including values for existing fields."
            }
        }
    }

    var id = ""
    var name = ""
    var role = Role.off
    var canDelete = false
    var canCreateFields = false

    var accessSummary: String {
        var labels = [role.rawValue.capitalized]
        if role == .write {
            if canDelete { labels.append("Delete records") }
            if canCreateFields { labels.append("Manage fields") }
        }
        return labels.joined(separator: " · ")
    }
}

private struct AgentChanges: Encodable {
    let name: String?
    let role: MCPAgent.Role
    let canDelete: Bool
    let canCreateFields: Bool
}

struct AgentEditor: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var draft: MCPAgent
    @State private var token: String?
    @State private var working = false
    @State private var confirmingRevoke = false
    @State private var error: String?
    private let original: MCPAgent

    init(agent: MCPAgent) {
        // A non-writer can have dormant flags set by another client. Never
        // silently enable those permissions when promoting the agent.
        var effective = agent
        if effective.role != .write {
            effective.canDelete = false
            effective.canCreateFields = false
        }
        original = effective
        _draft = State(initialValue: effective)
    }

    private var creating: Bool { original.id.isEmpty }
    private var name: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                if let token {
                    secretSection(token)
                } else {
                    permissions
                }
            }
            .formStyle(.grouped)
            .disabled(working)
            .navigationTitle(token != nil ? "Agent Token" : creating ? "New Agent" : "Edit Agent")
            .toolbar {
                if token == nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }.disabled(working)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if working {
                            ProgressView().accessibilityLabel("Updating agent")
                        } else {
                            Button(creating ? "Create" : "Save") { Task { await submit() } }
                                .disabled(name.isEmpty || name.unicodeScalars.count > 4096 || draft == original)
                        }
                    }
                } else {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            token = nil
                            dismiss()
                        }
                    }
                }
            }
        }
        .ownerSheetStyle()
        .interactiveDismissDisabled(working || token != nil)
        .onDisappear { token = nil }
        .alert("Couldn’t Update Agent", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) {
            Button("OK") { if creating { dismiss() } }
        } message: {
            Text(error ?? "")
        }
    }

    @ViewBuilder
    private var permissions: some View {
        Section("Identity") {
            if creating {
                TextField("Agent name", text: $draft.name)
                if name.unicodeScalars.count > 4096 {
                    Text("Use up to 4,096 characters.").foregroundStyle(.secondary)
                }
            } else {
                Text(original.name).font(.headline)
                Text(original.id).font(.caption.monospaced()).textSelection(.enabled)
                    .accessibilityLabel("Agent ID: \(original.id)")
            }
        }
        Section {
            Picker("Account role", selection: $draft.role) {
                ForEach(MCPAgent.Role.allCases, id: \.self) { role in
                    Text(role.rawValue.capitalized).tag(role)
                }
            }
            .onChange(of: draft.role) {
                if draft.role != .write {
                    draft.canDelete = false
                    draft.canCreateFields = false
                }
            }
        } footer: {
            Text(draft.role.explanation)
        }
        Section {
            Toggle("Delete records", isOn: $draft.canDelete)
            Toggle("Create or edit field definitions", isOn: $draft.canCreateFields)
        } header: {
            Text("Additional write permissions")
        } footer: {
            Text("Delete covers tasks, lists and field definitions. Switching away from Write clears both permissions.")
        }
        .disabled(draft.role != .write)

        if !creating {
            Section {
                Button("Revoke Agent", role: .destructive) { confirmingRevoke = true }
                    .confirmationDialog("Revoke “\(original.name)”?", isPresented: $confirmingRevoke,
                                        titleVisibility: .visible) {
                        Button("Revoke Agent", role: .destructive) { Task { await submit(revoke: true) } }
                    } message: {
                        Text("This permanently invalidates the agent’s token. To pause access instead, set the role to Off.")
                    }
            }
        }
    }

    private func secretSection(_ secret: String) -> some View {
        Section {
            Label("Token for \(name)", systemImage: "key.fill").font(.headline).foregroundStyle(.teal)
            Text("Select and copy this token now. Store it securely for the MCP client. You won’t be able to view it again.")
            if scenePhase == .active {
                Text(verbatim: secret)
                    .font(.body.monospaced())
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .privacySensitive()
            } else {
                Label("Token hidden", systemImage: "eye.slash")
            }
        }
    }

    private func submit(revoke: Bool = false) async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            if revoke {
                _ = try await store.request("DELETE", "/v1/agents/\(original.id)")
            } else {
                let body = try Wire.encode(AgentChanges(name: creating ? name : nil, role: draft.role,
                                                       canDelete: draft.role == .write && draft.canDelete,
                                                       canCreateFields: draft.role == .write && draft.canCreateFields))
                if creating {
                    struct Issued: Decodable { let token: String }
                    let data = try await store.request("POST", "/v1/agents", body: body)
                    let issued = try Wire.decode(Issued.self, data)
                    guard !issued.token.isEmpty else { throw StoreError("Missing token.") }
                    token = issued.token
                    return
                }
                _ = try await store.request("PATCH", "/v1/agents/\(original.id)", body: body)
            }
            dismiss()
        } catch {
            // A lost issuance response cannot be retrieved with a new request key.
            self.error = creating
                ? "No token was received. Check the refreshed agent list and revoke any new agent without a token before trying again."
                : error.localizedDescription
        }
    }
}
