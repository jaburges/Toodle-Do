#if os(macOS)
import SwiftUI
import ToodleVault
import UniformTypeIdentifiers

@MainActor
struct LocalVaultAgents: View {
    @ObservedObject var session: VaultSession
    @State private var request: PairingRequest?
    @State private var choosing = false
    @State private var fingerprint = ""
    @State private var consent = false
    @State private var revoking: String?

    private var confirmation: String {
        fingerprint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    var body: some View {
        Form {
            if let snapshot = session.snapshot {
                Section("Separate local access") {
                    Text("The Mac bridge uses separate keys and local permissions. REST roles, server tokens and server revocations never authorize or disable it.")
                    Text("Locking or quitting this app does not stop a paired bridge. Suspend or revoke its local access here.")
                    Text("A paired bridge is a trusted recipient of every private list. Tools return list IDs, task IDs, titles and completion only. A remote model can keep what it receives.")
                }
                Section("Local grants") {
                    if snapshot.agents.isEmpty { Text("No paired agents.").foregroundStyle(.secondary) }
                    ForEach(snapshot.agents.keys.sorted(), id: \.self) { id in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(verbatim: id)
                                Text(snapshot.agents[id] == .off ? "Suspended" : "Read only")
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if snapshot.agents[id] != .off {
                                Button("Suspend") { update(.suspend(id), revision: snapshot.revision) }
                            }
                            Button("Revoke", role: .destructive) { revoking = id }
                        }
                    }
                }
                Section {
                    Text("Suspending removes key access. Revoke and pair again to resume. Revoking rotates current list keys and denies the next request. It can’t recall prior responses, backups or copies. Stop the bridge and use its forget command to remove local credentials.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Section("Pair a trusted bridge") {
                    Text("Use toodle-vault-mcp pair on this Mac with this vault path. Keep the launch file secret. Import only the public JSON, never the launch file or recovery code.")
                    Text(verbatim: snapshot.url.path)
                        .textSelection(.enabled)
                        .font(.system(.caption, design: .monospaced))
                    Text("Copy the confirmation fingerprint from the trusted terminal before unlocking this sheet. Leaving the app locks it.")
                        .foregroundStyle(.secondary)
                    Button("Choose public pairing JSON…") {
                        clearRequest()
                        choosing = true
                    }
                    if let request, let id = request.agentID {
                        LabeledContent("Requested local identity", value: id)
                        if snapshot.agents[id] != nil {
                            Text("This identity already exists. Revoke it before pairing a new key.")
                        } else {
                            TextField("Full 64-character terminal fingerprint", text: $fingerprint)
                                .autocorrectionDisabled()
                                .writingToolsBehavior(.disabled)
                            if !confirmation.isEmpty {
                                Text(request.confirmation == confirmation ? "Fingerprint matches." : "Fingerprint does not match.")
                            }
                            Toggle("I trust this recipient with every current and future private list.", isOn: $consent)
                            Button("Grant read access") {
                                update(.approve(request, confirmation: confirmation), revision: snapshot.revision)
                            }
                            .disabled(!consent || request.confirmation != confirmation)
                        }
                        Button("Cancel pairing", action: clearRequest)
                    }
                }
            }
        }
        .navigationTitle("Local agent access")
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.json]) { result in
            switch result {
            case let .success(url):
                session.run { request = try await session.files.pairing(from: url) }
            case .failure:
                session.error = "Couldn’t read the public pairing file."
            }
        }
        .confirmationDialog("Revoke local access?", isPresented: Binding(
            get: { revoking != nil }, set: { if !$0 { revoking = nil } }
        ), titleVisibility: .visible, presenting: revoking) { id in
            Button("Revoke \(id)", role: .destructive) {
                if let revision = session.snapshot?.revision { update(.revoke(id), revision: revision) }
            }
        } message: { _ in
            Text("All current list keys will rotate. This does not revoke any separate server credential.")
        }
    }

    private func clearRequest() {
        request = nil
        fingerprint = ""
        consent = false
    }

    private func update(_ change: VaultFiles.GrantChange, revision: UInt64) {
        session.run {
            session.snapshot = try await session.files.changeGrant(change, revision: revision)
            clearRequest()
        }
    }
}
#endif
