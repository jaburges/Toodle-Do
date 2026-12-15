import Foundation

extension OfflineState {
    func validate(_ row: Row, deleting: Bool) throws {
        if !deleting, !validTitle(row.name) {
            throw StoreError("Enter a nonempty name or title of at most 4,096 characters.")
        }
        switch row {
        case .list(let list):
            if deleting {
                guard !tasks.contains(where: { $0.listId == list.id }) else {
                    throw StoreError("Move or delete this list’s tasks first.")
                }
            } else if list.isSmart || !ToodleList.colors.contains(list.color) || list.icon.map(validTitle) == false {
                throw StoreError("Choose a valid list, color and icon.")
            }
        case .field(let field):
            let existing = fields.first { $0.id == field.id }
            if deleting || existing?.kind != field.kind, tasks.contains(where: { $0.fields[field.id] != nil }) {
                throw StoreError("Remove this field from its tasks before deleting it or changing its type.")
            }
            if !deleting {
                let name = field.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard FieldDefinition.kinds.contains(field.kind), !fields.contains(where: {
                    $0.id != field.id && $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        .caseInsensitiveCompare(name) == .orderedSame
                }) else { throw StoreError("Choose a unique field name and a supported type.") }
            }
        case .task(let task):
            if deleting { return }
            guard lists.contains(where: { $0.id == task.listId }) else { throw StoreError("Choose an existing list.") }
            guard Toodle.priorities.contains(task.priority),
                  task.dueDate == nil || task.dueAt == nil,
                  [task.day, task.dueDate].compactMap({ $0 }).allSatisfy(validDay),
                  task.timeZone.map({ TimeZone(identifier: $0) != nil }) != false,
                  task.repeatRule.map({ ["daily", "weekly", "monthly", "yearly"].contains($0) }) != false else {
                throw StoreError("Check priority, dates, time zone and repeat settings.")
            }
            guard (task.tags + task.categories).allSatisfy(validTitle),
                  task.steps.allSatisfy({ Wire.validID($0.id) && validTitle($0.title) }),
                  Set(task.steps.map(\.id)).count == task.steps.count else {
                throw StoreError("Check tags, categories and checklist steps.")
            }
            var identities = Set<[String]>()
            for link in task.links {
                let identity = [link.provider, link.account, link.containerId, link.objectType, link.objectId]
                guard identity.allSatisfy(validTitle), identities.insert(identity).inserted,
                      link.url.map(validURL) != false else {
                    throw StoreError("Check external references for missing values, duplicates or invalid URLs.")
                }
            }
            for (id, value) in task.fields {
                guard let definition = fields.first(where: { $0.id == id }) else {
                    throw StoreError("This field no longer exists.")
                }
                let valid: Bool
                switch definition.kind {
                case "date": valid = validDay(value)
                case "checkbox": valid = ["true", "false"].contains(value)
                case "number": valid = value.wholeMatch(of: #/[+-]?(?:[0-9]+(?:\.[0-9]+)?|\.[0-9]+)/#) != nil
                case "url": valid = validURL(value)
                default: valid = definition.kind == "text"
                }
                if !valid { throw StoreError("Invalid value for \(definition.name).") }
            }
        }
    }
}

private func validTitle(_ value: String) -> Bool {
    value.unicodeScalars.count <= 4096 && value.contains { !$0.isWhitespace }
}

private func validDay(_ value: String) -> Bool {
    guard value.wholeMatch(of: #/[0-9]{4}-[0-9]{2}-[0-9]{2}/#) != nil else { return false }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.date(from: value).map { formatter.string(from: $0) == value } ?? false
}

private func validURL(_ value: String) -> Bool {
    guard !value.contains(where: { $0.isWhitespace || $0 == "\\" }),
          let url = URLComponents(string: value), let scheme = url.scheme?.lowercased() else { return false }
    return ["http", "https"].contains(scheme) && url.host?.isEmpty == false && url.user == nil && url.password == nil
}
