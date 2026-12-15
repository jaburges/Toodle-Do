import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

enum AccountPage: String, CaseIterable, Identifiable {
    case profile = "Profile", general = "General settings", fields = "Custom fields"
    case notifications = "Notifications", privacy = "Privacy & encryption", siri = "Siri & Shortcuts"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .profile: return "person"
        case .general: return "gearshape"
        case .fields: return "link"
        case .notifications: return "bell"
        case .privacy: return "lock"
        case .siri: return "waveform"
        }
    }
}

extension View {
    @ViewBuilder func daybreakSheet() -> some View {
        #if os(macOS)
        self.frame(minWidth: 480, idealWidth: 520, minHeight: 510, idealHeight: 610)
        #else
        self
        #endif
    }
}

struct AccountMenu: View {
    @AppStorage("displayName") private var name = "Me"
    let choose: (AccountPage) -> Void

    var body: some View {
        Menu {
            Text(name)
            Divider()
            ForEach(AccountPage.allCases) { page in
                Button(page.rawValue, systemImage: page.symbol) { choose(page) }
            }
        } label: {
            #if os(macOS)
            HStack {
                Avatar(size: 32)
                Text(name).lineLimit(1).fontWeight(.medium)
                Spacer()
                Image(systemName: "chevron.up").foregroundStyle(.secondary)
            }
            .padding(8).contentShape(Rectangle())
            #else
            Avatar().frame(width: 44, height: 44).contentShape(Circle())
            #endif
        }
        .accessibilityLabel("Profile and settings")
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
    }
}

struct AccountSheet: View {
    let page: AccountPage
    @Binding var selection: String
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var prefs: Preferences
    @AppStorage("displayName") private var name = "Me"
    @AppStorage("defaultList") private var defaultList = "personal"
    @AppStorage("leftSwipe") private var left = RowAction.delete
    @AppStorage("rightSwipe") private var right = RowAction.complete
    @AppStorage("seenSwipeIntro") private var seenIntro = false
    @AppStorage("notificationsEnabled") private var enabled = false
    @State private var choosePhoto = false
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var message: String?
    @State private var showWeather = false
    @State private var showAgents = false
    @State private var showProposals = false

    var body: some View {
        switch page {
        case .privacy: VaultView()
        case .fields: FieldsView()
        default:
            NavigationStack {
                Form {
                    switch page {
                    case .profile: profile
                    case .general: settings
                    case .notifications: notifications
                    case .siri: siri
                    default: EmptyView()
                    }
                    if let message { Text(message).foregroundStyle(.red) }
                }
                .formStyle(.grouped)
                .navigationTitle(page.rawValue)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                }
            }
            .daybreakSheet()
            .sheet(isPresented: $showWeather) { WeatherSettingsView().daybreakSheet() }
            .sheet(isPresented: $showAgents) { AgentSettingsView().daybreakSheet() }
            .sheet(isPresented: $showProposals) { ProposalInboxView().daybreakSheet() }
        }
    }

    @ViewBuilder private var profile: some View {
        Section {
            HStack {
                Avatar(size: 70)
                TextField("Display name", text: $name)
            }
            PhotosPicker(selection: $selectedPhoto, matching: .images) {
                Label("Choose from Photos", systemImage: "photo")
            }
            .task(id: selectedPhoto) {
                guard let item = selectedPhoto else { return }
                do {
                    guard let data = try await item.loadTransferable(type: Data.self) else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    guard !Task.isCancelled else { return }
                    try prefs.selectPhoto(data)
                    message = nil
                } catch {
                    if !Task.isCancelled { message = error.localizedDescription }
                }
                if selectedPhoto == item { selectedPhoto = nil }
            }
            Button("Choose image file", systemImage: "folder") { selectedPhoto = nil; choosePhoto = true }
            if prefs.photo != nil {
                Button("Remove photo", role: .destructive) { selectedPhoto = nil; prefs.photo = nil }
            }
        } footer: { Text("Your profile and appearance preferences are stored on this device.") }
        .fileImporter(isPresented: $choosePhoto, allowedContentTypes: [.image]) { result in
            do {
                try prefs.selectPhoto(result.get())
                message = nil
            } catch { message = error.localizedDescription }
        }
        Section("Future Toodle") {
            Label("Sharing tasks and lists with other users", systemImage: "person.2")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var settings: some View {
        Section("Account") {
            NavigationLink { ServerSettings() } label: {
                LabeledContent("Sync server", value: store.connected ? "Connected" : "Local only")
            }
            Button("AI agents", systemImage: "person.2.badge.gearshape") { showAgents = true }
            Button("Review suggestions", systemImage: "tray") { showProposals = true }
                .disabled(!store.connected)
        }
        Section("Daybreak") {
            NavigationLink("List settings") { ListPickerView(selection: $selection) }
            defaultPicker
            Button("Weather and scenery", systemImage: "cloud.sun") { showWeather = true }
            #if os(iOS)
            NavigationLink("Navigation bar") { SlotSettings(slots: prefs.slots) }
            #endif
        }
        #if os(iOS)
        Section {
            Picker("Swipe left", selection: $left) { swipeOptions }
            Picker("Swipe right", selection: $right) { swipeOptions }
            Button("Replay swipe guide") {
                seenIntro = false
                dismiss()
            }
        } header: { Text("Task swipes") } footer: {
            Text("Swipe the landscape to change lists. Swiping a task only affects that task.")
        }
        #endif
    }

    private var swipeOptions: some View {
        ForEach(RowAction.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
    }

    private var defaultPicker: some View {
        Picker("Default list", selection: $defaultList) {
            ForEach(store.lists) { list in Text(list.name).tag(list.id) }
        }
    }

    private var notifications: some View {
        Section {
            Toggle("Task reminders", isOn: Binding(get: { enabled }, set: { value in
                if !value { enabled = false; return }
                Task {
                    do {
                        enabled = try await ReminderService.shared.requestNotifications()
                        message = enabled ? nil : "Allow notifications in System Settings."
                    } catch { message = error.localizedDescription }
                }
            }))
        } footer: {
            Text("Set a reminder time on a task. Linking it to Apple Reminders replaces its Toodle-Do alert on this device. Daily summaries and quiet hours for server webhooks are configured on your server.")
        }
    }

    @ViewBuilder private var siri: some View {
        Section {
            defaultPicker
            Text("“Siri, add a task in Toodle-Do.”")
            Text("“Siri, what’s due in Toodle-Do?”")
            Text("“Siri, complete a task in Toodle-Do.”")
        } footer: { Text("Shortcuts can access ordinary tasks after authentication. Private lists are excluded.") }
        #if os(iOS)
        Section("Action Button") {
            Text("On a supported iPhone, go to Settings → Action Button → Shortcut. Choose Quick Add from Toodle-Do, then press and hold the Action Button to capture a task.")
        }
        #endif
    }
}

struct ServerSettings: View {
    @EnvironmentObject private var store: Store
    @State private var url = ""
    @State private var token = ""
    @State private var confirmConnect = false

    var body: some View {
        Form {
            if store.connected {
                Section {
                    Text(store.serverURL).textSelection(.enabled)
                    Button(store.syncing ? "Syncing…" : "Sync now") { Task { await store.sync() } }
                        .disabled(store.syncing)
                    Button("Disconnect", role: .destructive) { store.disconnect() }
                } footer: { Text("Disconnecting removes the owner credential. Tasks and queued changes stay on this device.") }
            } else {
                Section {
                    TextField("https://your-server.example", text: $url)
                        #if os(iOS)
                        .textInputAutocapitalization(.never).keyboardType(.URL)
                        #endif
                        .autocorrectionDisabled()
                    SecureField("Owner token", text: $token)
                    Button("Connect and sync") { confirmConnect = true }
                        .disabled(url.isEmpty || token.isEmpty || store.syncing)
                } footer: {
                    Text("Use the HTTPS base address without /v1 and the owner token from your installation. The token is stored in Keychain.")
                }
            }
            Section {
                LabeledContent("Pending edits", value: String(store.pendingCount))
                if let error = store.error { Text(error).foregroundStyle(.red) }
            }
            ForEach(store.conflicts) { conflict in
                Section("Sync conflict") {
                    Text(conflict.summary)
                    Button("Keep mine") { store.resolve(conflict, keepMine: true) }
                    Button("Use server", role: .destructive) { store.resolve(conflict, keepMine: false) }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Sync server")
        .onAppear { url = store.serverURL }
        .confirmationDialog("Connect to this server?", isPresented: $confirmConnect) {
            Button("Connect") {
                let credential = token
                token = ""
                Task { await store.connect(url: url, token: credential) }
            }
        } message: {
            Text("On first connection ordinary local changes will be uploaded. Switching servers replaces the synced local cache. Private lists are never sent.")
        }
    }
}
