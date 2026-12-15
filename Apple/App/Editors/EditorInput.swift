import Foundation

enum EditorInput {
    static func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func validLabel(_ value: String) -> Bool {
        !trimmed(value).isEmpty && value.unicodeScalars.count <= 4096
    }

    static func validURL(_ value: String) -> Bool {
        guard value.unicodeScalars.count <= 2083,
              !value.contains(where: { $0.isWhitespace || $0 == "\\" }),
              let parts = URLComponents(string: value),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.url != nil else { return false }
        return parts.port.map { (0...65535).contains($0) } ?? true
    }

    // Calendar-only values never travel through UTC midnight as a task instant.
    static func date(_ key: String, in zone: TimeZone = .gmt, hour: Int = 12) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...9999).contains(parts[0]) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let components = DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: hour)
        guard let date = calendar.date(from: components), Toodle.dateKey(date, zone: zone) == key else {
            return nil
        }
        return date
    }

    static func fieldError(_ value: String, kind: String) -> String? {
        switch kind {
        case "date":
            return date(value) == nil ? "Choose a valid date." : nil
        case "checkbox":
            return ["true", "false"].contains(value) ? nil : "Choose yes or no."
        case "number":
            let pattern = #"^[+-]?(?:[0-9]+(?:\.[0-9]+)?|\.[0-9]+)\z"#
            return value.range(of: pattern, options: .regularExpression) == nil
                ? "Enter a decimal number without thousands separators." : nil
        case "url":
            return validURL(value) ? nil : "Enter an HTTP or HTTPS URL without credentials."
        case "text":
            return nil
        default:
            return "This field type isn’t supported."
        }
    }

    static func linkError(_ links: [ExternalReference]) -> String? {
        var identities = Set<[String]>()
        for (index, link) in links.enumerated() {
            let labels = [link.provider, link.account, link.containerId, link.objectType, link.objectId]
            guard labels.allSatisfy(validLabel) else {
                return "Link \(index + 1): Enter a provider, account, container ID, object type and object ID (up to 4,096 characters each)."
            }
            if let url = link.url, !validURL(url) {
                return "Link \(index + 1): Enter an HTTP or HTTPS URL without credentials, or leave it blank."
            }
            guard identities.insert(labels).inserted else { return "This record is already linked." }
        }
        return nil
    }

    static func taskError(_ task: Toodle, lists: [ToodleList], fields: [FieldDefinition]) -> String? {
        guard validLabel(task.title) else { return "Enter a title of up to 4,096 characters." }
        guard lists.contains(where: { $0.id == task.listId && !$0.isSmart }) else {
            return "Choose an available list."
        }
        if !task.steps.allSatisfy({ validLabel($0.title) }) {
            return "Give each step a title of up to 4,096 characters or remove the step."
        }
        if !(task.tags + task.categories).allSatisfy(validLabel) {
            return "Name or remove each tag and category. Names can have up to 4,096 characters."
        }
        if task.dueAt != nil && task.dueDate != nil { return "Choose only one type of due date." }
        if [task.day, task.dueDate].compactMap({ $0 }).contains(where: { date($0) == nil }) {
            return "Choose a valid date for My Day and the deadline."
        }
        if let id = task.timeZone, TimeZone(identifier: id) == nil {
            return "Choose an available time zone."
        }
        for (id, value) in task.fields {
            guard let definition = fields.first(where: { $0.id == id }) else {
                return "A custom field is no longer available. Remove its value or reopen the task."
            }
            if let error = fieldError(value, kind: definition.kind) {
                return "\(definition.name): \(error)"
            }
        }
        return linkError(task.links)
    }
}
