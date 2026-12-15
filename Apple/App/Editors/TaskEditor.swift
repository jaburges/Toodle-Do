import SwiftUI

struct TaskEditor: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var original: Toodle
    @State private var task: Toodle
    @State private var initialReminder: Bool?
    @State private var linkReminder = false
    @State private var enableNotifications = false
    @State private var saving = false
    @State private var saved = false
    @State private var problem: String?
    @FocusState private var titleFocused: Bool

    init(task: Toodle) {
        _original = State(initialValue: task)
        _task = State(initialValue: task)
    }

    private var lists: [ToodleList] { store.lists.filter { !$0.isSmart } }
    private var isNew: Bool { original.version == 0 }
    private var changed: Bool {
        task != original || linkReminder != (initialReminder ?? false) || enableNotifications
    }

    var body: some View {
        EditorForm(title: isNew ? "New Task" : "Task Details", changed: changed,
                   saving: saving, save: save) {
            details
            TaskSteps(steps: $task.steps)
            TaskSchedule(task: $task, linkReminder: $linkReminder, enableNotifications: $enableNotifications)
            TaskLabels(values: $task.tags, name: "Tag", section: "Tags", symbol: "tag")
            TaskLabels(values: $task.categories, name: "Category", section: "Categories", symbol: "square.grid.2x2")
            TaskFields(values: $task.fields)
            TaskLinks(links: $task.links)
        }
        .onAppear {
            guard initialReminder == nil else { return }
            linkReminder = ReminderService.shared.usesAppleReminder(original)
            initialReminder = linkReminder
            if isNew {
                if !lists.contains(where: { $0.id == task.listId }) {
                    let preferred = UserDefaults.standard.string(forKey: "defaultList") ?? "personal"
                    task.listId = lists.first { $0.id == preferred }?.id ?? lists.first?.id ?? ""
                    original.listId = task.listId
                }
                titleFocused = task.title.isEmpty
            }
        }
        .alert(saved ? "Task Saved" : "Couldn’t Save Task", isPresented: Binding(
            get: { problem != nil }, set: { if !$0 { problem = nil } }
        )) {
            Button("OK", role: .cancel) { if saved { dismiss() } }
        } message: {
            Text(problem ?? "")
        }
    }

    @ViewBuilder private var details: some View {
        Section {
            HStack {
                Toggle("Completed", isOn: $task.done)
                    .toggleStyle(TaskMarkStyle(on: "checkmark.circle.fill", off: "circle"))
                    .help(task.done ? "Mark incomplete" : "Mark completed")
                TextField("Task title", text: $task.title, axis: .vertical)
                    .font(.title3.weight(.semibold))
                    .focused($titleFocused)
                    .lineLimit(1...5)
                Toggle("Favorite", isOn: $task.starred)
                    .toggleStyle(TaskMarkStyle(on: "star.fill", off: "star", color: .orange))
                    .help(task.starred ? "Remove from favorites" : "Add to favorites")
            }
            TextField("Notes", text: $task.notes, axis: .vertical)
                .lineLimit(3...10)
        }
        Section {
            Picker("List", selection: $task.listId) {
                if !lists.contains(where: { $0.id == task.listId }) {
                    Text("Select a list").tag(task.listId)
                }
                ForEach(lists) { list in
                    Label(list.name, systemImage: list.symbol).tag(list.id)
                }
            }
            Picker("Priority", selection: $task.priority) {
                ForEach(Toodle.priorities, id: \.self) { priority in
                    Text(priority.capitalized).tag(priority)
                }
            }
        }
    }

    private func save() {
        guard !saving, !saved else { return }
        let current = store.tasks.first { $0.id == task.id }
        guard current == (isNew ? nil : original),
              initialReminder == ReminderService.shared.usesAppleReminder(original) else {
            problem = "This task or its reminder changed elsewhere. Reopen it to edit the latest version."
            return
        }
        if let error = EditorInput.taskError(task, lists: lists, fields: store.fields) {
            problem = error
            return
        }
        guard current != task || changed else { dismiss(); return }
        guard current == task || store.save(task) else {
            problem = store.error ?? "Check your changes and try again."
            return
        }
        // Authorization and native side effects only happen after the local write succeeds.
        saved = true
        saving = true
        Task { await finishSave() }
    }

    private func finishSave() async {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-isolatedUITest") {
            saving = false
            dismiss()
            return
        }
        #endif
        let service = ReminderService.shared
        var warnings: [String] = []
        if initialReminder != linkReminder {
            do {
                if let latest = store.tasks.first(where: { $0.id == task.id }) {
                    try await service.setAppleReminder(linkReminder, for: latest)
                } else {
                    warnings.append("The task is no longer available to update Apple Reminders.")
                }
            } catch {
                warnings.append("Apple Reminders: \(error.localizedDescription)")
            }
        }
        if enableNotifications && !linkReminder && task.remindAt != nil {
            do {
                if try await service.requestNotifications() {
                    UserDefaults.standard.set(true, forKey: "notificationsEnabled")
                } else {
                    warnings.append("Notifications are off. Allow them in System Settings to receive alerts.")
                }
            } catch {
                warnings.append("Notifications: \(error.localizedDescription)")
            }
        }
        await service.reconcile(store.tasks)
        saving = false
        if warnings.isEmpty { dismiss() } else { problem = warnings.joined(separator: "\n\n") }
    }
}

private struct TaskMarkStyle: ToggleStyle {
    let on: String
    let off: String
    var color: Color = .teal

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            Image(systemName: configuration.isOn ? on : off)
                .font(.title2)
                .foregroundStyle(configuration.isOn ? color : .secondary)
                .frame(minWidth: 40, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

private struct TaskSteps: View {
    @Binding var steps: [ChecklistStep]
    @FocusState private var focus: String?

    var body: some View {
        Section {
            ForEach($steps) { $step in
                let id = step.id
                HStack {
                    Toggle("Complete \(step.title)", isOn: $step.done)
                        .toggleStyle(TaskMarkStyle(on: "checkmark.square.fill", off: "square"))
                    TextField("Step title", text: $step.title, axis: .vertical)
                        .focused($focus, equals: id)
                        .strikethrough(step.done)
                    RemoveValueButton(label: "Remove step \(step.title)") { steps.removeAll { $0.id == id } }
                }
            }
            .onMove { steps.move(fromOffsets: $0, toOffset: $1) }
            Button {
                let step = ChecklistStep(title: "")
                steps.append(step)
                focus = step.id
            } label: {
                Label("Add Step", systemImage: "plus")
            }
        } header: {
            HStack {
                Label("Steps", systemImage: "checklist")
                Spacer()
                if !steps.isEmpty { Text("\(steps.filter(\.done).count) of \(steps.count) done") }
            }
        }
    }
}

private struct TaskLabels: View {
    @Binding var values: [String]
    let name: String
    let section: String
    let symbol: String
    @FocusState private var focus: Int?

    var body: some View {
        Section {
            ForEach(Array(values.enumerated()), id: \.offset) { index, nameValue in
                HStack {
                    TextField(name, text: Binding(
                        get: { values.indices.contains(index) ? values[index] : "" },
                        set: { if values.indices.contains(index) { values[index] = $0 } }
                    ))
                    .focused($focus, equals: index)
                    RemoveValueButton(label: "Remove \(name) \(nameValue)") {
                        focus = nil
                        values.remove(at: index)
                    }
                }
            }
            Button {
                values.append("")
                focus = values.count - 1
            } label: {
                Label("Add \(name)", systemImage: "plus")
            }
        } header: {
            Label(section, systemImage: symbol)
        }
    }
}
