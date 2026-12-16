import LocalAuthentication
import SwiftUI
import ToodleVault
import UniformTypeIdentifiers

@MainActor
struct VaultView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var authentication: LAContext?
    @State private var unlocked = false
    @State private var awaitingActivation = false
    @State private var failure: String?

    var body: some View {
        // Keep the device prompt outside any navigation controller. UIKit
        // otherwise reassigns the sheet's navigation item during Face ID.
        unlockPrompt
            .sheet(isPresented: $unlocked) {
                VaultWorkspace(lock: lock)
                    .daybreakSheet()
                    .privacySensitive()
                    .overlay {
                        if phase != .active {
                            Rectangle().fill(.background).ignoresSafeArea()
                            Image(systemName: "lock.fill").font(.largeTitle).accessibilityLabel("Private content hidden")
                        }
                    }
            }
        #if os(macOS)
        .frame(minWidth: 510, idealWidth: 580, minHeight: 490, idealHeight: 650)
        #endif
        .onChange(of: phase) { _, next in
            if next == .background { lock() }
            if next == .active && awaitingActivation {
                awaitingActivation = false
                unlocked = true
            }
            #if os(macOS)
            if next == .inactive && unlocked { lock() }
            #endif
        }
        .onDisappear { if !unlocked { lock() } }
    }

    private var unlockPrompt: some View {
        Form {
            Section {
                Label("Private lists", systemImage: "lock.shield.fill")
                    .font(.title2.bold())
                Text("Opt in to a separate encrypted vault on this device. Your ordinary lists aren’t moved or copied.")
                Text("No server sync, widgets, reminders, Siri, Home Assistant or automatic AI access. Backups and recovery are your responsibility.")
                Button("Authenticate to continue", systemImage: "lock.open", action: authenticate)
                    .disabled(authentication != nil || awaitingActivation)
                if let failure {
                    Text(failure).foregroundStyle(.secondary)
                }
            } footer: {
                Text("Uses device biometrics or your passcode or password. Continuing does not create a vault.")
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .top) {
            HStack {
                Text("Privacy & encryption").font(.title2.bold())
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding()
            .background(.bar)
        }
    }

    private func authenticate() {
        guard phase == .active, authentication == nil, !awaitingActivation else { return }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            failure = error?.localizedDescription ?? "Set up a device passcode or password first."
            return
        }
        failure = nil
        authentication = context
        Task { @MainActor in
            let passed: Bool
            do {
                passed = try await context.evaluatePolicy(
                    .deviceOwnerAuthentication, localizedReason: "Access private lists and backups."
                )
            } catch {
                guard authentication === context else { return }
                failure = error.localizedDescription
                passed = false
            }
            guard authentication === context else { return }
            authentication = nil
            context.invalidate()
            guard passed, phase != .background else { return }
            // Face ID can finish before its system sheet returns the scene to active.
            if phase == .active { unlocked = true } else { awaitingActivation = true }
        }
    }

    private func lock() {
        let pending = authentication
        authentication = nil
        awaitingActivation = false
        unlocked = false
        pending?.invalidate()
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
                Button("Create private vault", systemImage: "lock.fill") { session.stage() }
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
