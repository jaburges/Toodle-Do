import Foundation
#if os(iOS)
import WidgetKit
#endif

enum WidgetSnapshot {
    #if os(iOS)
    static let kind = "ToodleDay"
    private static let group = "group.com.burgess.toodledo"
    private static var directory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    }
    private static var snapshot: URL? { directory?.appending(path: "day-v1.json") }
    private static let requestPrefix = "complete-v1-"
    #endif

    struct Row: Codable, Identifiable {
        let id: String
        let title: String
        let deadline: String?
        let dueAt: Date?
        var priority: String?
    }

    struct Day: Codable {
        let date: String
        let next: Row?
        let today: [Row]
        let count: Int
    }

    // Materialize only what fits on the widget, including a few midnight
    // rollovers while the app is closed. Never encode a Toodle into the group.
    static func days(_ tasks: [Toodle], now: Date) -> [Day] {
        let open = tasks.filter { !$0.done }.map { (task: $0, deadline: $0.deadline) }.sorted {
            let rankA = Toodle.priorities.firstIndex(of: $0.task.priority) ?? 1
            let rankB = Toodle.priorities.firstIndex(of: $1.task.priority) ?? 1
            if rankA != rankB { return rankA > rankB }
            let a = ($0.deadline ?? "~", $0.task.dueAt ?? .distantFuture, $0.task.starred ? 0 : 1, $0.task.id)
            let b = ($1.deadline ?? "~", $1.task.dueAt ?? .distantFuture, $1.task.starred ? 0 : 1, $1.task.id)
            return a < b
        }
        func row(_ task: Toodle) -> Row {
            Row(id: task.id, title: String(task.title.prefix(120)), deadline: task.deadline,
                dueAt: task.dueAt, priority: task.priority == "normal" ? nil : task.priority)
        }
        return (0..<7).compactMap { offset in
            guard let date = Calendar.current.date(byAdding: .day, value: offset, to: now) else { return nil }
            let key = Toodle.dateKey(date)
            // Equivalent to matches("today") for open tasks, using cached day
            // keys so this synchronous projection does not reformat each date.
            let today = open.filter { $0.task.day == key || $0.deadline.map { $0 <= key } == true }
            let next = today.first?.task ?? open.first?.task
            return Day(date: key, next: next.map(row),
                       today: today.prefix(3).map { row($0.task) }, count: today.count)
        }
    }

    #if os(iOS)
    static func publish(_ tasks: [Toodle]) {
        guard let snapshot else { return }
        do {
            let data = try JSONEncoder().encode(days(tasks, now: .now))
            try data.write(to: snapshot, options: [.atomic, .completeFileProtection])
        } catch {
            // In particular, don't replace a protected file while locked.
            return
        }
        WidgetCenter.shared.reloadTimelines(ofKind: kind)
    }

    static func read() -> Day? {
        guard let snapshot, let data = try? Data(contentsOf: snapshot),
              let days = try? JSONDecoder().decode([Day].self, from: data) else { return nil }
        let today = Toodle.dateKey()
        return days.first { $0.date == today }
    }

    private static func requests() -> [URL] {
        guard let directory, let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ) else { return [] }
        return files.filter { $0.lastPathComponent.hasPrefix(requestPrefix) }
    }

    static func pending() -> Set<String> {
        Set(requests().compactMap { try? String(contentsOf: $0, encoding: .utf8) })
    }

    // One atomic file per tap: no cross-process read/modify/write of an array.
    static func enqueue(_ id: String) throws {
        guard let directory else { throw CocoaError(.fileNoSuchFile) }
        let file = directory.appending(path: requestPrefix + UUID().uuidString)
        try Data(id.utf8).write(to: file, options: [.atomic, .completeFileProtection])
        WidgetCenter.shared.reloadTimelines(ofKind: kind)
    }

    static func consume() -> [String] {
        var ids = Set<String>()
        for file in requests() {
            guard let id = try? String(contentsOf: file, encoding: .utf8) else { continue }
            ids.insert(id)
            try? FileManager.default.removeItem(at: file)
        }
        if !ids.isEmpty { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
        return ids.sorted()
    }
    #else
    static func publish(_ tasks: [Toodle]) {}
    static func consume() -> [String] { [] }
    #endif
}
