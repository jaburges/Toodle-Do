import SwiftUI

struct AgentSettingsView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if store.connected {
                    AgentDirectory().id(store.serverURL)
                } else {
                    OwnerConnectionNeeded()
                }
            }
            .navigationTitle("MCP Agents")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .ownerSheetStyle()
    }
}

struct OwnerConnectionNeeded: View {
    var body: some View {
        ContentUnavailableView("Not Connected", systemImage: "network.slash",
                               description: Text("Connect to your sync server as the owner in Settings."))
    }
}

extension View {
    func ownerSheetStyle() -> some View {
        self.tint(.teal)
            #if os(macOS)
            .frame(minWidth: 460, idealWidth: 540, minHeight: 460, idealHeight: 600)
            #endif
    }
}

private struct AgentDirectory: View {
    @EnvironmentObject private var store: Store
    @State private var agents: [MCPAgent] = []
    @State private var loading = false
    @State private var error: String?
    @State private var editing: MCPAgent?
    @State private var reviewing = false

    var body: some View {
        Form {
            Section {
                Button {
                    reviewing = true
                } label: {
                    Label("Review Proposals", systemImage: "tray.full")
                }
            } footer: {
                Text("Access applies to all ordinary lists on this account. Private vault access is managed separately through the local bridge.")
            }

            Section("Agents") {
                if loading {
                    ProgressView("Loading agents…")
                } else if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                } else if agents.isEmpty {
                    Text("No agents have been added.").foregroundStyle(.secondary)
                }
                ForEach(agents) { agent in
                    Button {
                        editing = agent
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "person.crop.circle")
                                .font(.title2)
                                .foregroundStyle(.teal)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(agent.name).font(.headline)
                                Text(agent.accessSummary).font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Edit permissions or revoke access")
                }
                Button {
                    editing = MCPAgent()
                } label: {
                    Label("Add Agent", systemImage: "plus")
                }
            }
            .disabled(loading)
        }
        .formStyle(.grouped)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh Agents", systemImage: "arrow.clockwise") { Task { await reload() } }
                    .disabled(loading)
            }
        }
        .task { await reload() }
        .sheet(item: $editing, onDismiss: { Task { await reload() } }) { agent in
            AgentEditor(agent: agent)
        }
        .sheet(isPresented: $reviewing) { ProposalInboxView() }
    }

    private func reload() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let data = try await store.request("GET", "/v1/agents")
            let rows = try Wire.decode([MCPAgent].self, data)
            guard rows.allSatisfy({ Wire.validID($0.id) }), Set(rows.map(\.id)).count == rows.count else {
                throw StoreError("Invalid agent list.")
            }
            agents = rows.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            error = nil
        } catch {
            agents = []
            self.error = error.localizedDescription
        }
    }
}
