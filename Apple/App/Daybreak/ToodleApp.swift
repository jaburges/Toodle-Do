import SwiftUI

@main
struct ToodleApp: App {
    var body: some Scene {
        WindowGroup {
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-isolatedUITest") {
                TestWorkspace()
            } else {
                DaybreakRoot()
            }
            #else
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                DaybreakRoot()
            }
            #endif
        }
        #if os(macOS)
        .defaultSize(width: 940, height: 710)
        .commands { CommandGroup(replacing: .newItem) {} }
        #endif
    }
}

#if DEBUG && targetEnvironment(simulator)
// Exercise the real workspace without publishing test tasks to a user's widgets or server.
private struct TestWorkspace: View {
    @StateObject private var store = Store(directory: URL.temporaryDirectory.appending(path: UUID().uuidString))
    @StateObject private var prefs = Preferences(defaults: UserDefaults(suiteName: UUID().uuidString)!)
    @State private var selection = "today"
    private let defaults: UserDefaults = {
        let suite = UserDefaults(suiteName: "TestWorkspace")!
        if ProcessInfo.processInfo.arguments.contains("-firstLaunch") {
            suite.removePersistentDomain(forName: "TestWorkspace")
        }
        return suite
    }()

    var body: some View {
        Workspace(selection: $selection, now: .now)
            .environmentObject(store)
            .environmentObject(prefs)
            .defaultAppStorage(defaults)
    }
}
#endif

private struct DaybreakRoot: View {
    @StateObject private var store = Store.shared
    @StateObject private var prefs = Preferences()
    @Environment(\.scenePhase) private var phase
    @AppStorage("notificationsEnabled") private var notifications = false
    @AppStorage("defaultList") private var defaultList = "personal"
    @State private var selection = "today"
    @State private var now = Date.now

    var body: some View {
        Workspace(selection: $selection, now: now)
            .environmentObject(store)
            .environmentObject(prefs)
            .tint(.accentColor)
            .onChange(of: store.lists, initial: true) { _, lists in
                guard !store.loadFailed else { return }
                let ids = Set(prefs.all(lists).map(\.id))
                prefs.slots.reconcile(ids)
                if !ids.contains(selection) { selection = "today" }
                if !lists.contains(where: { $0.id == defaultList }) {
                    defaultList = lists.first?.id ?? ""
                }
            }
            .task(id: phase) {
                guard phase == .active, !store.loadFailed else { return }
                for id in WidgetSnapshot.consume() {
                    guard var item = store.tasks.first(where: { $0.id == id && !$0.done }) else { continue }
                    item.done = true
                    if !store.save(item) {
                        #if os(iOS)
                        try? WidgetSnapshot.enqueue(id)
                        #endif
                    }
                }
                WidgetSnapshot.publish(store.tasks)
                await reconcile()
                while !Task.isCancelled {
                    now = .now
                    await store.sync()
                    do { try await Task.sleep(for: .seconds(45)) } catch { return }
                }
            }
            .onChange(of: store.tasks) { Task { await reconcile() } }
            .onChange(of: notifications) { Task { await reconcile() } }
    }

    private func reconcile() async {
        guard !store.loadFailed else { return }
        await ReminderService.shared.reconcile(store.tasks)
    }
}

private struct Panel: Identifiable {
    enum Page {
        case task(Toodle), account(AccountPage), lists, list(ToodleList), slot(Int), server
    }
    let id = UUID()
    let page: Page
    init(_ page: Page) { self.page = page }
}

private struct UndoEdit: Identifiable {
    let id = UUID()
    let original: Toodle
    let action: RowAction
}

private struct Workspace: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var prefs: Preferences
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("seenSwipeIntro") private var seen = false
    @AppStorage("serverSetupComplete") private var setupComplete = false
    @AppStorage("defaultList") private var defaultList = "personal"
    @Binding var selection: String
    let now: Date
    @State private var panel: Panel?
    @State private var undo: UndoEdit?
    @State private var searching = false
    @State private var term = ""
    @FocusState private var focused: Bool

    private var lists: [ToodleList] { prefs.all(store.lists) }
    private var current: ToodleList { lists.first { $0.id == selection } ?? prefs.smart[0] }
    private func neighbor(_ offset: Int) -> ToodleList {
        let all = lists
        let index = all.firstIndex { $0.id == selection } ?? 0
        return all[(index + offset + all.count) % all.count]
    }

    private var visible: [Toodle] {
        let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.tasks.filter {
            searching && !query.isEmpty ? $0.contains(query) : $0.matches(selection, now: now)
        }.sorted {
            let a = Toodle.priorities.firstIndex(of: $0.priority) ?? 1
            let b = Toodle.priorities.firstIndex(of: $1.priority) ?? 1
            if a != b { return a > b }
            return ($0.deadline ?? "~", $0.dueAt ?? .distantFuture) < ($1.deadline ?? "~", $1.dueAt ?? .distantFuture)
        }
    }

    var body: some View {
        entry
            .onChange(of: store.serverURL, initial: true) {
                if !store.serverURL.isEmpty { setupComplete = true }
                undo = nil
            }
            .sheet(item: $panel) { route in sheet(route.page).daybreakSheet() }
            .onChange(of: selection) { endSearch(); seen = true }
            .onChange(of: panel?.id) { if panel != nil { seen = true } }
            .onOpenURL { url in
                guard url.scheme == "toodledo", panel == nil else { return }
                switch url.host {
                case "add": selection = "today"; endSearch(); add()
                case "today": selection = "today"; endSearch()
                case "task":
                    if let task = store.tasks.first(where: { $0.id == url.lastPathComponent }) {
                        panel = Panel(.task(task))
                    }
                default: break
                }
            }
    }

    @ViewBuilder private var entry: some View {
        if !setupComplete && !store.loadFailed && store.serverURL.isEmpty {
            ServerSettings(onSkip: {
                store.error = nil
                setupComplete = true
            })
        } else {
            layout
        }
    }

    @ViewBuilder private var layout: some View {
        #if os(macOS)
        NavigationSplitView {
            VStack(spacing: 6) {
                List(selection: Binding<String?>(get: { selection }, set: { if let id = $0 { selection = id } })) {
                    ForEach(prefs.smart) { list in sidebar(list) }
                    Section("My lists") {
                        ForEach(lists.filter { !$0.isSmart }) { list in sidebar(list) }
                    }
                }
                Button("New list", systemImage: "plus") { panel = Panel(.list(ToodleList(name: ""))) }
                    .buttonStyle(.plain).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                Divider()
                AccountMenu { panel = Panel(.account($0)) }.padding(6)
            }
            .navigationSplitViewColumnWidth(min: 185, ideal: 220)
            .navigationTitle("Toodle-Do")
        } detail: {
            content.frame(minWidth: 470, minHeight: 460)
        }
        #else
        content.safeAreaInset(edge: .bottom, spacing: 0) { navbar }
        #endif
    }

    private func sidebar(_ list: ToodleList) -> some View {
        HStack {
            Label(list.id == "today" ? "My Day" : list.name, systemImage: list.symbol)
                .tint(list.tint)
            Spacer()
            let count = store.tasks.filter { !$0.done && $0.matches(list.id, now: now) }.count
            if count > 0 { Text(String(count)).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(.vertical, 5).tag(list.id)
        .contextMenu {
            Button("List settings", systemImage: "gearshape") { panel = Panel(.list(list)) }
        }
    }

    private var navbar: some View {
        HStack(spacing: 2) {
            ForEach(prefs.slots.ids.indices, id: \.self) { index in
                let list = lists.first { $0.id == prefs.slots.ids[index] }
                let selected = list?.id == selection
                Button {
                    if let list { selection = list.id; endSearch() } else { panel = Panel(.slot(index)) }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: list?.symbol ?? "plus.circle.dashed").font(.title3)
                        if let list { Text(list.name).font(.caption2.weight(.medium)).lineLimit(1) }
                    }
                    .frame(maxWidth: .infinity, minHeight: 51)
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                    .background(selected ? Color.accentColor.opacity(0.11) : .clear, in: Capsule())
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(list?.name ?? "Configure navbar slot \(index + 1)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .buttonStyle(.plain).padding(6)
        .background(.regularMaterial)
    }

    private var content: some View {
        VStack(spacing: 0) {
            DayHeader(count: store.tasks.filter { !$0.done && $0.matches("today", now: now) }.count,
                      date: now, next: neighbor(1), choose: { panel = Panel(.account($0)) }, page: page)
            ListHeading(list: current, page: page, picker: { panel = Panel(.lists) }, add: add) {
                searching = true
                focused = true
                seen = true
            }
            if searching {
                HStack {
                    TextField("Search all tasks", text: $term).textFieldStyle(.roundedBorder).focused($focused)
                    Button("Cancel", action: endSearch).keyboardShortcut(.cancelAction)
                }.padding(.horizontal).padding(.bottom, 8)
            }
            if let message = store.error ?? (!store.conflicts.isEmpty ? "Resolve a sync conflict" : nil) {
                Button { panel = Panel(.server) } label: {
                    Label(message, systemImage: "exclamationmark.triangle").lineLimit(2)
                }.font(.caption).padding(6)
            }
            TaskRows(tasks: visible, open: { panel = Panel(.task($0)) }, action: perform, page: page)
                .id(selection)
                .overlay(alignment: .bottom) { undoBanner }
        }
    }

    @ViewBuilder private var undoBanner: some View {
        if let undo {
            HStack {
                Text(undo.action == .delete ? "Task deleted" : "Task updated")
                Button("Undo") { restore(undo) }.fontWeight(.semibold)
            }
            .padding().background(.regularMaterial, in: Capsule()).padding()
            .task(id: undo.id) {
                do { try await Task.sleep(for: .seconds(7)) } catch { return }
                if self.undo?.id == undo.id { self.undo = nil }
            }
        }
    }

    @ViewBuilder private func sheet(_ page: Panel.Page) -> some View {
        switch page {
        case .task(let task): TaskEditor(task: task)
        case .account(let page): AccountSheet(page: page, selection: $selection)
        case .list(let list): ListSettings(list: list)
        case .lists: NavigationStack {
            ListPickerView(selection: $selection).toolbar { Button("Done") { panel = nil } }
        }
        case .slot(let index): NavigationStack {
            SlotSettings(slots: prefs.slots, focus: index).toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { panel = nil } }
            }
        }
        case .server: NavigationStack {
            ServerSettings().toolbar { Button("Done") { panel = nil } }
        }
        }
    }

    private func page(_ offset: Int) {
        withAnimation(reduceMotion ? nil : .snappy) { selection = neighbor(offset).id }
    }

    private func endSearch() { searching = false; term = "" }

    private func add() {
        guard !store.lists.isEmpty else { panel = Panel(.list(ToodleList(name: ""))); return }
        var task = Toodle(listId: current.isSmart ? defaultList : selection, title: "")
        if selection == "today" { task.day = Toodle.dateKey() }
        if selection == "important" { task.starred = true }
        if selection == "planned" { task.dueDate = Toodle.dateKey() }
        panel = Panel(.task(task))
    }

    private func perform(_ task: Toodle, _ action: RowAction) {
        seen = true
        var changed = task
        switch action {
        case .none: return
        case .complete: changed.done.toggle()
        case .star: changed.starred.toggle()
        case .delete: break
        }
        if action == .delete ? store.delete(task) : store.save(changed) {
            undo = UndoEdit(original: task, action: action)
        }
    }

    private func restore(_ edit: UndoEdit) {
        var original = edit.original
        if edit.action == .delete {
            original.id = UUID().uuidString
            original.version = 0
        } else {
            original.version += 1
        }
        if store.save(original) { undo = nil }
    }
}
