import SwiftUI

@MainActor
struct PrivateListEditor: View {
    @ObservedObject var session: VaultSession
    let list: PrivateList?
    @State private var name: String

    init(session: VaultSession, list: PrivateList?) {
        self.session = session
        self.list = list
        _name = State(initialValue: list?.name ?? "")
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Form {
            Section {
                TextField("List name", text: $name)
                    .autocorrectionDisabled()
                    .writingToolsBehavior(.disabled)
            } footer: {
                Text("Only saved inside this vault. Enabled local agents can read tasks in every private list, including new lists.")
            }
        }
        .navigationTitle(list == nil ? "New private list" : "Rename private list")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    var updated = list ?? PrivateList(name: trimmed)
                    updated.name = trimmed
                    session.save(updated, backFrom: list.map { .rename($0.id) } ?? .createList)
                }
                .disabled(trimmed.isEmpty)
            }
        }
    }
}

@MainActor
struct PrivateListView: View {
    @ObservedObject var session: VaultSession
    let id: String
    @State private var deleting = false

    var body: some View {
        Group {
            if let list = session.list(id) {
                List {
                    Section {
                        LabeledContent("List", value: list.name)
                        NavigationLink(value: PrivateRoute.task(id, nil)) {
                            Label("Add task", systemImage: "plus")
                        }
                    }
                    Section("Tasks") {
                        if list.tasks.isEmpty {
                            Text("No private tasks yet.").foregroundStyle(.secondary)
                        }
                        ForEach(list.tasks) { task in
                            HStack(spacing: 12) {
                                Button {
                                    var updated = list
                                    guard let index = updated.tasks.firstIndex(where: { $0.id == task.id }) else { return }
                                    updated.tasks[index].done.toggle()
                                    session.save(updated)
                                } label: {
                                    Image(systemName: task.done ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .frame(minWidth: 32, minHeight: 44)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(task.done ? "Reopen task" : "Complete task")
                                NavigationLink(value: PrivateRoute.task(id, task.id)) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(task.title).strikethrough(task.done)
                                        Text(task.priority.capitalized)
                                            .font(.caption).foregroundStyle(.secondary)
                                        if let due = task.dueAt {
                                            Text("Due \(due.formatted(date: .abbreviated, time: .shortened))")
                                                .font(.caption)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    Section {
                        NavigationLink("Rename list", value: PrivateRoute.rename(id))
                        Button("Delete private list", role: .destructive) { deleting = true }
                            .confirmationDialog("Delete this list and all its tasks?", isPresented: $deleting, titleVisibility: .visible) {
                                Button("Delete list and tasks", role: .destructive) { session.remove(id) }
                            } message: {
                                Text("This can’t be undone. Earlier exported backups won’t change.")
                            }
                    }
                }
            }
        }
        .navigationTitle("Private list")
    }
}

@MainActor
struct PrivateTaskEditor: View {
    @ObservedObject var session: VaultSession
    let list: PrivateList
    let taskID: String?
    @State private var task: Toodle
    @State private var deleting = false

    init(session: VaultSession, list: PrivateList, taskID: String?) {
        self.session = session
        self.list = list
        self.taskID = taskID
        let existing = list.tasks.first { $0.id == taskID }
        _task = State(initialValue: existing ?? Toodle(listId: list.id, title: ""))
    }

    private var trimmed: String { task.title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var route: PrivateRoute { .task(list.id, taskID) }

    var body: some View {
        Form {
            Section("Task") {
                TextField("Title", text: $task.title)
                TextField("Notes", text: $task.notes, axis: .vertical)
                    .lineLimit(3...10)
                Toggle("Completed", isOn: $task.done)
                Picker("Priority", selection: $task.priority) {
                    ForEach(Toodle.priorities, id: \.self) { priority in
                        Text(priority.capitalized).tag(priority)
                    }
                }
            }
            Section {
                optionalDate("Starts", value: $task.startAt)
                optionalDate("Due", value: $task.dueAt)
            } footer: {
                Text("Times use the current time zone. Private dates don’t schedule alerts or reminders.")
            }
            if taskID != nil {
                Section {
                    Button("Delete task", role: .destructive) { deleting = true }
                        .confirmationDialog("Delete this private task?", isPresented: $deleting, titleVisibility: .visible) {
                            Button("Delete task", role: .destructive) {
                                var updated = list
                                updated.tasks.removeAll { $0.id == taskID }
                                session.save(updated, backFrom: route)
                            }
                        }
                }
            }
        }
        .autocorrectionDisabled()
        .writingToolsBehavior(.disabled)
        .navigationTitle(taskID == nil ? "New private task" : "Private task")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save).disabled(trimmed.isEmpty)
            }
        }
    }

    @ViewBuilder
    private func optionalDate(_ title: String, value: Binding<Date?>) -> some View {
        Toggle(title, isOn: Binding(
            get: { value.wrappedValue != nil },
            set: { value.wrappedValue = $0 ? .now : nil }
        ))
        if let date = value.wrappedValue {
            DatePicker("\(title) at", selection: Binding(
                get: { value.wrappedValue ?? date },
                set: { value.wrappedValue = $0 }
            ), displayedComponents: [.date, .hourAndMinute])
        }
    }

    private func save() {
        var updated = list
        var item = task
        item.title = trimmed
        if let taskID {
            guard let index = updated.tasks.firstIndex(where: { $0.id == taskID }) else { return }
            updated.tasks[index] = item
        } else {
            updated.tasks.append(item)
        }
        session.save(updated, backFrom: route)
    }
}
