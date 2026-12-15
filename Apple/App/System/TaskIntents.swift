import AppIntents
import Foundation

@MainActor
private func saveShortcut(_ task: Toodle, in store: Store) async throws -> ToodleEntity {
    guard store.save(task) else { throw ShortcutError.notSaved }
    let entity = ToodleEntity(task, lists: store.lists)
    // The local outbox is the commit point, even if Shortcuts has no network.
    await ReminderService.shared.reconcile(store.tasks)
    return entity
}

struct QuickAddIntent: AppIntent {
    static let title: LocalizedStringResource = "Quick Add"
    static let description = IntentDescription("Add a task to your default list or choose a list.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Title", requestValueDialog: "What would you like to remember?")
    var taskTitle: String
    @Parameter(title: "List")
    var list: ToodleListEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$taskTitle)") { \.$list }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<ToodleEntity> & ProvidesDialog {
        let store = try shortcutStore()
        let title = taskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.unicodeScalars.count <= 4096 else { throw ShortcutError.invalidTitle }
        let lists = store.lists.filter { !$0.isSmart }
        let preferred = UserDefaults.standard.string(forKey: "defaultList") ?? "personal"
        let fallback = lists.first { $0.id == "personal" } ?? lists.first
        let target = lists.first { $0.id == (list?.id ?? preferred) } ?? (list == nil ? fallback : nil)
        guard let target else { throw ShortcutError.stale }
        let result = try await saveShortcut(Toodle(listId: target.id, title: title), in: store)
        return .result(value: result, dialog: "Added to \(target.name).")
    }
}

struct MyDayIntent: AppIntent {
    static let title: LocalizedStringResource = "My Day"
    static let description = IntentDescription("Find open tasks for today, including overdue tasks.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[ToodleEntity]> & ProvidesDialog {
        let store = try shortcutStore()
        let now = Date.now
        let tasks = store.tasks.filter { !$0.done && $0.matches("today", now: now) }
            .map { ToodleEntity($0, lists: store.lists) }
        let summary = tasks.prefix(3).map { String($0.title.prefix(120)) }.joined(separator: ", ")
        let dialog: IntentDialog = tasks.isEmpty ? "All clear for today." : "My Day (\(tasks.count)): \(summary)"
        return .result(value: tasks, dialog: dialog)
    }
}

struct CompleteToodleIntent: AppIntent {
    static let title: LocalizedStringResource = "Complete Task"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Task")
    var task: ToodleEntity
    static var parameterSummary: some ParameterSummary { Summary("Complete \(\.$task)") }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<ToodleEntity> & ProvidesDialog {
        let store = try shortcutStore()
        guard var current = store.tasks.first(where: { $0.id == task.id }) else { throw ShortcutError.stale }
        if current.done {
            return .result(value: ToodleEntity(current, lists: store.lists), dialog: "Already complete.")
        }
        current.done = true
        let result = try await saveShortcut(current, in: store)
        return .result(value: result, dialog: "Task completed.")
    }
}

struct RescheduleToodleIntent: AppIntent {
    static let title: LocalizedStringResource = "Reschedule Task"
    static let description = IntentDescription("Set a timed deadline. My Day, start and reminder stay unchanged.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Task")
    var task: ToodleEntity
    @Parameter(title: "New deadline", kind: .dateTime)
    var deadline: Date
    static var parameterSummary: some ParameterSummary { Summary("Reschedule \(\.$task) to \(\.$deadline)") }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<ToodleEntity> & ProvidesDialog {
        let store = try shortcutStore()
        guard var current = store.tasks.first(where: { $0.id == task.id && !$0.done }) else {
            throw ShortcutError.stale
        }
        current.dueDate = nil
        current.dueAt = deadline
        let result = try await saveShortcut(current, in: store)
        return .result(value: result, dialog: "Deadline updated.")
    }
}

struct ToodleShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: QuickAddIntent(), phrases: [
            "Quick add in \(.applicationName)", "Add a task in \(.applicationName)"
        ], shortTitle: "Quick Add", systemImageName: "plus.circle")
        AppShortcut(intent: MyDayIntent(), phrases: [
            "My day in \(.applicationName)", "What’s due in \(.applicationName)"
        ], shortTitle: "My Day", systemImageName: "sun.max")
        AppShortcut(intent: CompleteToodleIntent(), phrases: [
            "Complete a task in \(.applicationName)"
        ], shortTitle: "Complete Task", systemImageName: "checkmark.circle")
        AppShortcut(intent: RescheduleToodleIntent(), phrases: [
            "Reschedule a task in \(.applicationName)"
        ], shortTitle: "Reschedule Task", systemImageName: "calendar")
    }
}
