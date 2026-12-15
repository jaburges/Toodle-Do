import Foundation

protocol Record: Identifiable, Codable, Equatable, Sendable where ID == String {
    var id: String { get set }
    var version: Int { get set }
    static var collection: String { get }
}

struct ToodleList: Record {
    static let collection = "lists"
    var id = UUID().uuidString
    var name: String
    var color = "ocean"
    var icon: String?
    var version = 0

    static let initial = [
        ToodleList(id: "work", name: "Work", color: "ocean", version: 1),
        ToodleList(id: "personal", name: "Personal", color: "iris", version: 1),
        ToodleList(id: "home", name: "Home", color: "honey", version: 1)
    ]
    static let smart = [
        ToodleList(id: "today", name: "Today", color: "lagoon"),
        ToodleList(id: "important", name: "Important", color: "berry"),
        ToodleList(id: "planned", name: "Planned", color: "slate")
    ]
    var isSmart: Bool { Self.smart.contains { $0.id == id } }
    static let colors = ["lagoon", "ocean", "iris", "honey", "berry", "slate"]
    static let symbols = ["calendar", "briefcase", "person", "house", "star", "clock", "heart",
                          "person.2", "envelope", "doc", "photo", "checkmark.circle", "cart",
                          "airplane", "books.vertical", "folder"]
    var symbol: String {
        if let icon { return icon }
        let hints = [
            ("calendar", ["today", "calendar", "event"]), ("briefcase", ["work", "project", "office"]),
            ("person", ["personal"]), ("house", ["home", "house", "chores", "garden"]),
            ("star", ["important", "favorite"]), ("clock", ["planned", "schedule", "later"]),
            ("heart", ["health", "fitness"]), ("person.2", ["family", "team", "friends"]),
            ("envelope", ["mail", "inbox"]), ("doc", ["doc", "paperwork"]), ("photo", ["photo", "picture"]),
            ("checkmark.circle", ["done", "checklist"]), ("cart", ["shop", "grocer", "market"]),
            ("airplane", ["travel", "trip", "vacation"]), ("books.vertical", ["read", "book", "school"])
        ]
        return hints.first { category in
            category.1.contains { name.localizedCaseInsensitiveContains($0) }
        }?.0 ?? "folder"
    }
}

struct FieldDefinition: Record {
    static let collection = "fields"
    var id = UUID().uuidString
    var name: String
    var kind = "text"
    var version = 0
    static let kinds = ["text", "number", "date", "checkbox", "url"]
}

struct ChecklistStep: Identifiable, Codable, Equatable, Sendable {
    var id = UUID().uuidString
    var title: String
    var done = false
}

struct ExternalReference: Codable, Equatable, Sendable {
    var provider: String
    var account: String
    var containerId: String
    var objectType: String
    var objectId: String
    var url: String?
}

struct Toodle: Record {
    static let collection = "tasks"
    var id = UUID().uuidString
    var listId: String
    var title: String
    var notes = ""
    var done = false
    var starred = false
    var priority = "normal"
    var day: String?
    var dueAt: Date?
    var dueDate: String?
    var remindAt: Date?
    var startAt: Date?
    var repeatRule: String?
    var timeZone: String?
    var tags: [String] = []
    var categories: [String] = []
    var steps: [ChecklistStep] = []
    var fields: [String: String] = [:]
    var links: [ExternalReference] = []
    var version = 0

    static let priorities = ["low", "normal", "high", "urgent"]
    static func dateKey(_ date: Date = .now, zone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }
    var deadline: String? { dueDate ?? dueAt.map { Self.dateKey($0) } }
    func matches(_ list: String, now: Date = .now) -> Bool {
        switch list {
        case "today":
            let today = Self.dateKey(now)
            return day == today || deadline == today || (!done && deadline.map { $0 < today } == true)
        case "important": return starred
        case "planned": return deadline != nil || startAt != nil || remindAt != nil
        default: return listId == list
        }
    }

    func contains(_ term: String) -> Bool {
        let text = [title, notes, priority] + tags + categories + steps.map(\.title) + Array(fields.values)
        return term.isEmpty || text.contains { $0.localizedCaseInsensitiveContains(term) }
    }
}
