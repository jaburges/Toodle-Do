import EventKit
import Foundation

enum ReminderError: LocalizedError {
    case access, noCalendar, unavailable, deleted

    var errorDescription: String? {
        switch self {
        case .access: return "Allow full Reminders access in Settings to manage linked copies."
        case .noCalendar: return "Select a writable default list in Apple Reminders."
        case .unavailable: return "The linked reminder can’t be found. Check Apple Reminders before relinking."
        case .deleted: return "This task is no longer available."
        }
    }
}

// EventKit identifiers are device-local. Don't put them into synced task.links
// or use an incoming external reference as authority to edit a reminder.
@MainActor
final class AppleReminderCopies {
    private struct Link: Codable {
        let local: String
        let external: String?
    }

    private static let key = "appleReminderLinks.v1"
    private lazy var events = EKEventStore()
    private var links: [String: Link] {
        didSet {
            if let data = try? JSONEncoder().encode(links) {
                UserDefaults.standard.set(data, forKey: Self.key)
            }
        }
    }

    init() {
        let data = UserDefaults.standard.data(forKey: Self.key)
        links = data.flatMap { try? JSONDecoder().decode([String: Link].self, from: $0) } ?? [:]
    }

    var linked: Set<String> { Set(links.keys) }
    var authorized: Bool { EKEventStore.authorizationStatus(for: .reminder) == .fullAccess }

    func requestAccess() async throws {
        if !authorized {
            guard try await events.requestFullAccessToReminders() else { throw ReminderError.access }
        }
    }

    private func url(_ id: String) -> URL {
        URL(string: "toodledo://task")!.appending(path: id)
    }

    private func lookup(_ id: String, link: Link) -> EKReminder? {
        if let item = events.calendarItem(withIdentifier: link.local) as? EKReminder, item.url == url(id) {
            return item
        }
        // A full EventKit resync can change the local ID. Never guess by title.
        guard let external = link.external, !external.isEmpty else { return nil }
        let matches = events.calendarItems(withExternalIdentifier: external)
            .compactMap { $0 as? EKReminder }.filter { $0.url == url(id) }
        return matches.count == 1 ? matches.first : nil
    }

    func remove(_ id: String) throws {
        guard let link = links[id] else { return }
        guard authorized else { throw ReminderError.access }
        if let reminder = lookup(id, link: link) {
            try events.remove(reminder, commit: true)
        }
        links[id] = nil
    }

    func update(_ task: Toodle) throws {
        guard authorized else { throw ReminderError.access }
        let reminder: EKReminder
        if let link = links[task.id] {
            guard let item = lookup(task.id, link: link) else { throw ReminderError.unavailable }
            reminder = item
        } else {
            guard let calendar = events.defaultCalendarForNewReminders(), calendar.allowsContentModifications else {
                throw ReminderError.noCalendar
            }
            reminder = EKReminder(eventStore: events)
            reminder.calendar = calendar
            reminder.url = url(task.id)
        }

        let due = Self.dueComponents(task)
        // iOS requires a start date whenever a due date is present.
        let start = task.startAt.map { Self.components($0, zone: task.timeZone) } ?? due
        let alarm = task.done ? nil : task.remindAt.flatMap { $0 > .now ? $0 : nil }
        if reminder.title != task.title { reminder.title = task.title }
        if reminder.startDateComponents != start { reminder.startDateComponents = start }
        if reminder.dueDateComponents != due { reminder.dueDateComponents = due }
        if reminder.isCompleted != task.done { reminder.isCompleted = task.done }
        if reminder.alarms?.first?.absoluteDate != alarm || (reminder.alarms?.count ?? 0) != (alarm == nil ? 0 : 1) {
            reminder.alarms = alarm.map { [EKAlarm(absoluteDate: $0)] } ?? []
        }
        // The backend alone creates the next occurrence after completion.
        if reminder.hasRecurrenceRules { reminder.recurrenceRules = nil }
        if reminder.hasChanges { try events.save(reminder, commit: true) }
        if links[task.id]?.local != reminder.calendarItemIdentifier ||
            links[task.id]?.external != reminder.calendarItemExternalIdentifier {
            links[task.id] = Link(local: reminder.calendarItemIdentifier,
                                  external: reminder.calendarItemExternalIdentifier)
        }
    }

    private static func components(_ date: Date, zone: String?) -> DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone.flatMap(TimeZone.init(identifier:)) ?? .current
        return calendar.dateComponents([.calendar, .timeZone, .year, .month, .day, .hour, .minute, .second], from: date)
    }

    static func dueComponents(_ task: Toodle) -> DateComponents? {
        if let instant = task.dueAt { return components(instant, zone: task.timeZone) }
        guard let date = task.dueDate else { return nil }
        let parts = date.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return DateComponents(calendar: Calendar(identifier: .gregorian),
                              year: parts[0], month: parts[1], day: parts[2])
    }
}
