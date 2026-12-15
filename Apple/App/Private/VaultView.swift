import LocalAuthentication
import SwiftUI
import ToodleVault
import UniformTypeIdentifiers

@MainActor
struct VaultView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var authentication: LAContext?
    @State private var unlocked: UUID?
    @State private var denied = false

    var body: some View {
        ZStack {
            Group {
                if let unlocked {
                    VaultWorkspace(lock: lock)
                        .id(unlocked)
                } else {
                    NavigationStack {
                        Form {
                            Section {
                                Label("Private lists", systemImage: "lock.shield.fill")
                                    .font(.title2.bold())
                                Text("Opt in to a separate encrypted vault on this device. Your ordinary lists aren’t moved or copied.")
                                Text("No server sync, widgets, reminders, Siri, Home Assistant or automatic AI access. Backups and recovery are your responsibility.")
                                Button("Authenticate to continue", systemImage: "lock.open", action: authenticate)
                                    .disabled(authentication != nil)
                                if denied {
                                    Text("Authentication didn’t complete. Set up device authentication or try again.")
                                        .foregroundStyle(.secondary)
                                }
                            } footer: {
                                Text("Uses device biometrics or your passcode or password. Continuing does not create a vault.")
                            }
                        }
                        .formStyle(.grouped)
                        .navigationTitle("Privacy & encryption")
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close") { dismiss() }
                            }
                        }
                    }
                }
            }
            .privacySensitive()
            .opacity(phase == .active ? 1 : 0)
            .accessibilityHidden(phase != .active)
            if phase != .active {
                Image(systemName: "lock.fill").font(.largeTitle).accessibilityLabel("Private content hidden")
            }
        }
        #if os(macOS)
        .frame(minWidth: 510, idealWidth: 580, minHeight: 490, idealHeight: 650)
        #endif
        .onChange(of: phase) { _, next in
            if next == .background { lock() }
            #if os(macOS)
            if next == .inactive && unlocked != nil { lock() }
            #endif
        }
        .onDisappear(perform: lock)
    }

    private func authenticate() {
        guard authentication == nil else { return }
        let context = LAContext()
        denied = false
        authentication = context
        Task {
            let passed = (try? await context.evaluatePolicy(
                .deviceOwnerAuthentication, localizedReason: "Access private lists and backups."
            )) == true
            guard authentication === context else { return }
            authentication = nil
            context.invalidate()
            if passed { unlocked = UUID() } else { denied = true }
        }
    }

    private func lock() {
        authentication?.invalidate()
        authentication = nil
        unlocked = nil
    }
}

enum PrivateRoute: Hashable {
    case restore, createList, list(String), rename(String), task(String, String?)
    #if os(macOS)
    case bridge
    #endif
}

@MainActor
final class VaultSession: ObservableObject {
    let files = VaultFiles()
    @Published var path: [PrivateRoute] = []
    @Published var snapshot: PrivateSnapshot?
    @Published var recoveryCode: String?
    @Published var busy = false
    @Published var error: String?
    @Published var loaded = false

    func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await action()
            } catch VaultError.conflict {
                error = "The vault changed. Lock and reopen it before trying again. Your change wasn’t applied to the newer revision."
            } catch VaultError.keychain {
                error = "The device key is unavailable. Check that this device is unlocked and the app has Keychain access."
            } catch PrivateFileError.wrongPairing {
                error = "This request or fingerprint doesn’t match this vault."
            } catch PrivateFileError.tooLarge {
                error = "Choose a regular file within the size limit."
            } catch VaultError.alreadyExists {
                error = "A vault or identity already exists. Nothing was overwritten."
            } catch {
                self.error = "Couldn’t complete this operation. Check the selected file, recovery code and device access. Reopen the vault to verify its current state."
            }
        }
    }

    func load() {
        run {
            self.snapshot = try await self.files.load()
            self.loaded = true
        }
    }

    func stage(backup: URL? = nil, code: String = "") {
        run {
            self.recoveryCode = try await self.files.stage(backup: backup, code: code)
            self.path.removeAll()
        }
    }

    func confirm() {
        run {
            self.snapshot = try await self.files.confirm()
            self.recoveryCode = nil
        }
    }

    func list(_ id: String) -> PrivateList? {
        snapshot?.lists.first { $0.id == id }
    }

    func save(_ list: PrivateList, backFrom route: PrivateRoute? = nil) {
        guard let revision = snapshot?.revision else { return }
        run {
            self.snapshot = try await self.files.save(list, revision: revision)
            if let route, self.path.last == route { self.path.removeLast() }
        }
    }

    func remove(_ id: String) {
        guard let revision = snapshot?.revision else { return }
        run {
            self.snapshot = try await self.files.remove(id, revision: revision)
            self.path.removeAll()
        }
    }
}

private struct EncryptedExport: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let bytes: Data

    init(bytes: Data) { self.bytes = bytes }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw VaultError.invalidVault }
        bytes = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}

@MainActor
private struct VaultWorkspace: View {
    let lock: () -> Void
    @StateObject private var session = VaultSession()
    @State private var archive: EncryptedExport?
    @State private var exporting = false

    var body: some View {
        NavigationStack(path: $session.path) {
            Group {
                if !session.loaded {
                    if session.busy {
                        ProgressView("Checking private storage…")
                    } else {
                        ContentUnavailableView("Vault unavailable", systemImage: "lock.trianglebadge.exclamationmark",
                                               description: Text("Lock and try again. No replacement was created."))
                    }
                } else if let code = session.recoveryCode {
                    RecoveryConfirmation(code: code, confirm: session.confirm)
                } else if let snapshot = session.snapshot {
                    home(snapshot)
                } else {
                    setup
                }
            }
            .navigationTitle("Private lists")
            .navigationDestination(for: PrivateRoute.self) { route in
                destination(route)
                    .toolbar {
                        ToolbarItem(placement: .secondaryAction) {
                            Button("Lock private lists", systemImage: "lock.fill", action: lock)
                        }
                    }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Lock", systemImage: "lock.fill", action: lock)
                }
            }
        }
        .formStyle(.grouped)
        .disabled(session.busy)
        .overlay { if session.busy && session.loaded { ProgressView().padding().background(.regularMaterial, in: Capsule()) } }
        .interactiveDismissDisabled(session.busy)
        .task { if !session.loaded { session.load() } }
        .alert("Private lists", isPresented: Binding(
            get: { session.error != nil }, set: { if !$0 { session.error = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(session.error ?? "") }
        .fileExporter(isPresented: $exporting, document: archive, contentType: .data,
                      defaultFilename: "Toodle-private.vault") { result in
            archive = nil
            if case .failure = result { session.error = "The encrypted backup wasn’t saved." }
        }
    }

    private var setup: some View {
        Form {
            Section("Set up on this device") {
                Text("Private lists use AES-256 encryption with hybrid post-quantum key protection. The vault stays local unless you export it.")
                Text("A backup reveals list IDs, recipient identities, roles and sizes. Names and tasks stay encrypted. Existing ordinary copies and backups are not erased.")
                Button("Create private vault", systemImage: "lock.badge.plus") { session.stage() }
                NavigationLink("Restore encrypted backup", value: PrivateRoute.restore)
            }
            Section("Before you start") {
                Text("Keep your recovery code offline and export a fresh encrypted backup after changes. Losing both device access and the code means permanent loss.")
            }
        }
    }

    private func home(_ snapshot: PrivateSnapshot) -> some View {
        Form {
            Section {
                ForEach(snapshot.lists) { list in
                    NavigationLink(value: PrivateRoute.list(list.id)) {
                        LabeledContent(list.name, value: "\(list.tasks.filter { !$0.done }.count) open")
                    }
                }
                NavigationLink(value: PrivateRoute.createList) {
                    Label("New private list", systemImage: "plus")
                }
            } header: {
                Text("On this device only")
            } footer: {
                Text("Lock or leave the app to hide private data. Unsaved edits are discarded on lock.")
            }
            #if os(macOS)
            Section {
                NavigationLink(value: PrivateRoute.bridge) {
                    LabeledContent("Local agent access", value: "\(snapshot.agents.values.filter { $0 != .off }.count) enabled")
                }
                if snapshot.agents.values.contains(where: { $0 != .off }) {
                    Text("Local agents can still read private tasks while this sheet is locked.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            #endif
            Section {
                Button("Export encrypted backup", systemImage: "square.and.arrow.up") {
                    session.run {
                        archive = try await EncryptedExport(bytes: session.files.backup())
                        exporting = true
                    }
                }
            } footer: {
                Text("Exports all private lists, public recipient information and IDs, never your recovery code. Save the code separately. Restore is available only on a fresh installation without a vault.")
            }
        }
    }

    @ViewBuilder
    private func destination(_ route: PrivateRoute) -> some View {
        switch route {
        case .restore:
            RestoreVault(session: session)
        case .createList:
            PrivateListEditor(session: session, list: nil)
        case let .list(id):
            PrivateListView(session: session, id: id)
        case let .rename(id):
            if let list = session.list(id) { PrivateListEditor(session: session, list: list) }
        case let .task(listID, taskID):
            if let list = session.list(listID) { PrivateTaskEditor(session: session, list: list, taskID: taskID) }
        #if os(macOS)
        case .bridge:
            LocalVaultAgents(session: session)
        #endif
        }
    }
}
