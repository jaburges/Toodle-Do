import Foundation

struct StoreError: LocalizedError {
    var message: String
    var errorDescription: String? { message }

    init(_ message: String) { self.message = message }
}

enum Wire {
    static func encode<T: Encodable>(_ item: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(item)
    }

    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }

    static func validID(_ id: String) -> Bool {
        (1...100).contains(id.utf8.count) && id.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }
}

enum Row: Codable, Equatable {
    case list(ToodleList)
    case task(Toodle)
    case field(FieldDefinition)

    var record: any Record {
        switch self {
        case .list(let x): return x
        case .task(let x): return x
        case .field(let x): return x
        }
    }

    var collection: String { type(of: record).collection }
    var path: String { "/v1/\(collection)/\(record.id)" }
    var name: String {
        switch self {
        case .list(let x): return x.name
        case .task(let x): return x.title
        case .field(let x): return x.name
        }
    }

    func versioned(_ version: Int) -> Row {
        switch self {
        case .list(var x): x.version = version; return .list(x)
        case .task(var x): x.version = version; return .task(x)
        case .field(var x): x.version = version; return .field(x)
        }
    }

    func replacingID(of old: Row, with newID: String) -> Row {
        switch self {
        case .list(var list):
            if path == old.path { list.id = newID }
            return .list(list)
        case .field(var field):
            if path == old.path { field.id = newID }
            return .field(field)
        case .task(var task):
            if path == old.path { task.id = newID }
            if case .list(let list) = old, task.listId == list.id { task.listId = newID }
            if case .field(let field) = old, let value = task.fields.removeValue(forKey: field.id) {
                task.fields[newID] = value
            }
            return .task(task)
        }
    }

    func decodeResponse(_ data: Data) throws -> Row {
        let row: Row
        switch self {
        case .list: row = .list(try Wire.decode(ToodleList.self, data))
        case .task: row = .task(try Wire.decode(Toodle.self, data))
        case .field: row = .field(try Wire.decode(FieldDefinition.self, data))
        }
        guard row.path == path, row.record.version > 0, row.record.version < Int.max else {
            throw StoreError("Unexpected record returned by the server.")
        }
        return row
    }

    func properties() throws -> [String: Any] {
        let data = try Wire.encode(record)
        guard var result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw StoreError("Cannot encode this record.")
        }
        result.removeValue(forKey: "version")
        return result
    }
}

struct Mutation: Codable, Identifiable {
    var id = UUID()
    var previous: Row?
    var desired: Row?

    var target: Row { desired ?? previous! }
    var method: String { previous == nil ? "POST" : desired == nil ? "DELETE" : "PATCH" }
    var path: String { previous?.path ?? "/v1/\(target.collection)" }

    func body() throws -> Data? {
        guard let desired else { return nil }
        var values = try desired.properties()
        if let previous {
            let original = try previous.properties()
            // Codable omits nil optionals; PATCH only clears them with explicit null.
            for (key, old) in original {
                if let new = values[key] {
                    if (old as? NSObject)?.isEqual(new) == true { values.removeValue(forKey: key) }
                } else {
                    values[key] = NSNull()
                }
            }
            values.removeValue(forKey: "id")
        }
        return try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
    }
}

struct SyncConflict: Identifiable, Codable {
    let id: UUID
    let summary: String
    let remote: Row?
    let retiredID: Bool
}

struct OfflineState: Codable {
    var endpoint: String?
    var reconnect = false
    var lists = ToodleList.initial
    var tasks: [Toodle] = []
    var fields: [FieldDefinition] = []
    var pending: [Mutation] = []
    var conflict: SyncConflict?

    func current(_ row: Row) -> Row? {
        switch row {
        case .list(let x): return lists.first { $0.id == x.id }.map(Row.list)
        case .task(let x): return tasks.first { $0.id == x.id }.map(Row.task)
        case .field(let x): return fields.first { $0.id == x.id }.map(Row.field)
        }
    }

    mutating func apply(_ row: Row, deleting: Bool = false) {
        switch row {
        case .list(let x): lists.apply(x, deleting: deleting)
        case .task(let x): tasks.apply(x, deleting: deleting)
        case .field(let x): fields.apply(x, deleting: deleting)
        }
    }

    mutating func edit(_ row: Row, deleting: Bool) throws {
        let before = current(row)
        guard Wire.validID(row.record.id), row.record.version < Int.max - 1,
              row.record.version == (before?.record.version ?? 0), !deleting || before != nil,
              !pending.contains(where: { $0.desired == nil && $0.target.path == row.path }) else {
            throw StoreError("This record has changed or was deleted. Reopen it before editing.")
        }
        try validate(row, deleting: deleting)
        if !deleting, before == row { return }
        let next = row.versioned(row.record.version + 1)
        pending.append(Mutation(previous: before, desired: deleting ? nil : next))
        apply(next, deleting: deleting)
    }

    mutating func resolve(_ id: UUID, keepMine: Bool) throws {
        guard let conflict, conflict.id == id, let head = pending.first, head.id == id else { return }
        guard !keepMine || (conflict.remote?.record.version ?? 0) < Int.max - pending.count else {
            throw StoreError("Cannot rebase onto this server version.")
        }
        self.conflict = nil
        let old = head.target
        apply(old, deleting: true)
        if !keepMine {
            pending.removeAll { $0.target.path == old.path }
            if let remote = conflict.remote { apply(remote) }
            return
        }

        // Deleted IDs are permanently reserved. Recreate under a new ID and
        // retarget queued dependent tasks, without reordering unrelated actions.
        let recreate = conflict.retiredID && head.desired != nil
        let newID = recreate ? UUID().uuidString : old.record.id
        var base = conflict.remote
        var queue: [Mutation] = []
        for change in pending {
            if change.target.path == old.path {
                let desired = change.desired?.replacingID(of: old, with: newID)
                    .versioned((base?.record.version ?? 0) + 1)
                if desired?.versioned(0) != base?.versioned(0) {
                    queue.append(Mutation(previous: base, desired: desired))
                    base = desired
                }
            } else if recreate, let desired = change.desired?.replacingID(of: old, with: newID),
                      desired != change.desired {
                queue.append(Mutation(previous: change.previous, desired: desired))
                if current(desired)?.record.version == desired.record.version { apply(desired) }
            } else {
                queue.append(change)
            }
        }
        pending = queue
        if let base { apply(base) }
    }
}

private extension Array where Element: Record {
    mutating func apply(_ item: Element, deleting: Bool) {
        if let index = firstIndex(where: { $0.id == item.id }) {
            if deleting { remove(at: index) } else { self[index] = item }
        } else if !deleting {
            append(item)
        }
    }
}
