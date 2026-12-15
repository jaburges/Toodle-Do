import SwiftUI

struct TaskSchedule: View {
    @Binding var task: Toodle
    @Binding var linkReminder: Bool
    @Binding var enableNotifications: Bool
    @AppStorage("notificationsEnabled") private var notificationsEnabled = false

    private enum Deadline { case none, date, time }
    private var zone: TimeZone {
        task.timeZone.flatMap(TimeZone.init(identifier:)) ?? .current
    }

    private var deadline: Binding<Deadline> {
        Binding(get: {
            task.dueAt != nil ? .time : (task.dueDate != nil ? .date : .none)
        }, set: { mode in
            let key = task.dueDate ?? Toodle.dateKey(task.dueAt ?? .now, zone: zone)
            switch mode {
            case .none:
                task.dueAt = nil
                task.dueDate = nil
            case .date:
                task.dueAt = nil
                task.dueDate = key
                pinZone()
            case .time:
                if task.dueDate != nil {
                    guard let instant = EditorInput.date(key, in: zone, hour: 9) else { return }
                    task.dueAt = instant
                } else if task.dueAt == nil {
                    task.dueAt = nextHour
                }
                task.dueDate = nil
                pinZone()
            }
        })
    }

    private var nextHour: Date {
        Calendar.current.dateInterval(of: .hour, for: .now)?.end ?? .now.addingTimeInterval(3600)
    }

    private func pinZone() {
        if task.timeZone == nil { task.timeZone = zone.identifier }
    }

    private var startsLate: Bool {
        guard let start = task.startAt else { return false }
        if let due = task.dueAt { return start > due }
        if let day = task.dueDate { return Toodle.dateKey(start, zone: zone) > day }
        return false
    }

    private func instantPicker(_ title: String, _ date: Binding<Date>) -> some View {
        DatePicker(title, selection: date)
            .environment(\.timeZone, zone)
            .onChange(of: date.wrappedValue) { _, _ in pinZone() }
    }

    var body: some View {
        Section {
            Toggle(isOn: Binding(
                get: { task.day != nil },
                set: { task.day = $0 ? Toodle.dateKey() : nil }
            )) {
                Label("My Day", systemImage: "sun.max")
            }
            if let day = Binding($task.day) {
                CalendarDayPicker(label: "Plan for", key: day)
                if task.day != Toodle.dateKey() {
                    Button("Move to Today") { task.day = Toodle.dateKey() }
                }
            }
        } footer: {
            Text("Planning a day doesn’t change the deadline.")
        }

        Section {
            Picker("Due", selection: deadline) {
                Text("None").tag(Deadline.none)
                Text("Date only").tag(Deadline.date)
                Text("Date & time").tag(Deadline.time)
            }
            if let date = Binding($task.dueDate) {
                CalendarDayPicker(label: "Due date", key: date)
            }
            if let time = Binding($task.dueAt) {
                instantPicker("Due at", time)
            }
            Toggle("Start date", isOn: Binding(
                get: { task.startAt != nil },
                set: { enabled in
                    task.startAt = enabled ? min(.now, task.dueAt ?? .now) : nil
                    if enabled { pinZone() }
                }
            ))
            if let start = Binding($task.startAt) {
                instantPicker("Starts", start)
                if startsLate {
                    Label("The start is after the deadline.", systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Picker("Repeat", selection: $task.repeatRule) {
                Text("Never").tag(String?.none)
                ForEach(["daily", "weekly", "monthly", "yearly"], id: \.self) { rule in
                    Text(rule.capitalized).tag(Optional(rule))
                }
            }
            .onChange(of: task.repeatRule) { _, rule in
                if rule != nil { pinZone() }
            }
            NavigationLink {
                ZoneSelection(selection: $task.timeZone)
            } label: {
                LabeledContent("Time zone", value: zone.identifier.replacingOccurrences(of: "_", with: " "))
            }
        } header: {
            Label("Schedule", systemImage: "calendar")
        } footer: {
            Text("Changing time zone converts exact times and sets the zone for repeats. Date-only values stay on the same day.")
        }

        Section {
            Toggle("Notify me", isOn: Binding(
                get: { task.remindAt != nil },
                set: { enabled in
                    task.remindAt = enabled ? task.dueAt ?? nextHour : nil
                    if enabled { pinZone() } else { enableNotifications = false }
                }
            ))
            if let reminder = Binding($task.remindAt) {
                instantPicker("Notify at", reminder)
                if !notificationsEnabled && !linkReminder {
                    Toggle("Enable app notifications on this device", isOn: $enableNotifications)
                }
            }
            Toggle("Link to Apple Reminders", isOn: $linkReminder)
                .onChange(of: linkReminder) { _, linked in
                    if linked { enableNotifications = false }
                }
        } header: {
            Label("Alerts", systemImage: "bell")
        } footer: {
            if linkReminder {
                Text("Apple Reminders will handle this task’s alerts. Turning off the link removes the linked copy when you save.")
            } else if task.remindAt != nil && !notificationsEnabled && !enableNotifications {
                Text("The alert time will be saved, but app notifications are off on this device.")
            } else if let time = task.remindAt, time <= .now {
                Text("This alert time has already passed.")
            } else {
                Text("Linking adds a copy to Apple Reminders. Permissions are requested after saving.")
            }
        }
    }
}

private struct ZoneSelection: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var selection: String?
    @State private var search = ""

    var body: some View {
        List {
            if search.isEmpty {
                Button("Use Current Zone (\(TimeZone.current.identifier))") {
                    selection = TimeZone.current.identifier
                    dismiss()
                }
            }
            ForEach((["Etc/UTC"] + TimeZone.knownTimeZoneIdentifiers.filter { $0 != "Etc/UTC" }).filter {
                search.isEmpty || $0.localizedCaseInsensitiveContains(search.replacingOccurrences(of: " ", with: "_"))
            }, id: \.self) { id in
                Button {
                    selection = id
                    dismiss()
                } label: {
                    HStack {
                        Text(id.replacingOccurrences(of: "_", with: " "))
                        Spacer()
                        if id == (selection ?? TimeZone.current.identifier) {
                            Image(systemName: "checkmark").accessibilityLabel("Selected")
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .searchable(text: $search, prompt: "Search time zones")
        .navigationTitle("Time Zone")
    }
}
