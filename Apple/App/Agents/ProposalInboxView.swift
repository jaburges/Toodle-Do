import Combine
import SwiftUI

struct ProposalInboxView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if store.connected {
                    PendingProposals().id(store.serverURL)
                } else {
                    OwnerConnectionNeeded()
                }
            }
            .navigationTitle("Proposals")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .ownerSheetStyle()
    }
}

private struct PendingProposals: View {
    @EnvironmentObject private var store: Store
    @State private var proposals: [AgentProposal] = []
    @State private var selected: AgentProposal?
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        ZStack {
            if loading {
                ProgressView("Checking proposals…")
            } else if let error {
                ContentUnavailableView("Couldn’t Load Proposals", systemImage: "exclamationmark.triangle",
                                       description: Text(error))
            } else if proposals.isEmpty {
                ContentUnavailableView("No Pending Proposals", systemImage: "checkmark.circle",
                                       description: Text("Agent suggestions will appear here for your review."))
            } else {
                List(proposals) { proposal in
                    Button {
                        selected = proposal
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(proposal.agentName).font(.headline)
                                Text(proposal.summary).lineLimit(3)
                                Text("^[\(proposal.operations.count) operation](inflect: true)")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.teal)
                        }
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Review all operations")
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh Proposals", systemImage: "arrow.clockwise") { Task { await reload() } }
                    .disabled(loading)
            }
        }
        .task { await reload() }
        .navigationDestination(item: $selected) { proposal in
            ProposalReview(proposal: proposal) {
                selected = nil
                proposals.removeAll { $0.id == proposal.id }
                await reload()
            }
        }
    }

    private func reload() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            proposals = try AgentProposal.decode(await store.request("GET", "/v1/proposals"))
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct ProposalReview: View {
    @EnvironmentObject private var store: Store
    @State private var confirming = false
    @State private var working = false
    @State private var error: String?
    let proposal: AgentProposal
    let decided: () async -> Void

    private var deletes: Bool { proposal.operations.contains { $0.action == "delete" } }

    var body: some View {
        Form {
            Section("Submitted by") {
                Text(proposal.agentName).font(.headline)
                if let id = proposal.agentID {
                    Text(id).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
            Section("Agent summary") {
                Text(verbatim: proposal.summary)
            }
            ForEach(proposal.operations.indices, id: \.self) { index in
                let operation = proposal.operations[index]
                Section {
                    Text(verbatim: operation.json)
                        .font(.callout.monospaced())
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                } header: {
                    Label("\(index + 1) of \(proposal.operations.count) · \(operation.action.capitalized) · \(operation.collection)",
                          systemImage: operation.action == "delete" ? "trash" : "square.and.pencil")
                        .foregroundStyle(operation.action == "delete" ? Color.red : Color.primary)
                }
            }
            Section {
                Text("Approval runs every operation above in order as the owner, even if the agent can’t make those changes directly.")
                if !store.conflicts.isEmpty {
                    Label("Resolve sync conflicts before approving.", systemImage: "exclamationmark.triangle")
                }
                if working {
                    ProgressView("Updating proposals…")
                } else {
                    Button("Approve All Operations") { confirming = true }
                        .disabled(store.syncing || !store.conflicts.isEmpty)
                        .confirmationDialog("Approve all operations?", isPresented: $confirming,
                                            titleVisibility: .visible) {
                            Button("Approve All", role: deletes ? .destructive : nil) {
                                Task { await decide(approve: true) }
                            }
                        } message: {
                            Text(deletes ? "This includes permanent deletions." : "Changes will be applied to your account immediately.")
                        }
                    Button("Dismiss Proposal", role: .destructive) { Task { await decide(approve: false) } }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Review Proposal")
        .navigationBarBackButtonHidden(working)
        .interactiveDismissDisabled(working)
        .alert("Couldn’t Confirm Decision", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(error ?? "") }
    }

    private func decide(approve: Bool) async {
        guard !working else { return }
        working = true
        defer { working = false }
        let decision = approve ? "approve" : "dismiss"
        do {
            _ = try await store.request("POST", "/v1/proposals/\(proposal.id)/\(decision)")
            // A sync already in progress might have fetched its snapshot before the decision.
            for await busy in store.$syncing.values where !busy { break }
            await store.sync()
            if approve { await ReminderService.shared.reconcile(store.tasks) }
            await decided()
        } catch {
            self.error = "\(error.localizedDescription) Refresh the inbox to check its status. If the proposal is stale, dismiss it and request a new one."
        }
    }
}
