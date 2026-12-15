import AppIntents
import Foundation
#if os(iOS)
import UIKit
#endif

struct ToodleEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Toodle"
    static let defaultQuery = ToodleQuery()

    let id: String
    @Property(title: "Title") var title: String
    let subtitle: String

    init(_ task: Toodle, lists: [ToodleList]) {
        id = task.id
        let list = lists.first { $0.id == task.listId }?.name ?? task.listId
        subtitle = [list, task.deadline].compactMap { $0 }.joined(separator: " · ")
        title = task.title
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(subtitle)")
    }
}

struct ToodleListEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Toodle list"
    static let defaultQuery = ToodleListQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

enum ShortcutError: LocalizedError {
    case locked, stale, invalidTitle, notSaved

    var errorDescription: String? {
        switch self {
        case .locked: return "Unlock this device and try again."
        case .stale: return "This task or list is no longer available. Choose another in Toodle-Do."
        case .invalidTitle: return "Enter a task title of 1–4,096 characters."
        case .notSaved: return "Couldn’t save the change. Open Toodle-Do to check your workspace."
        }
    }
}

@MainActor
func shortcutStore() throws -> Store {
    #if os(iOS)
    guard UIApplication.shared.isProtectedDataAvailable else { throw ShortcutError.locked }
    #endif
    return Store.shared
}

struct ToodleQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [ToodleEntity] {
        let store = try shortcutStore()
        return identifiers.compactMap { id in
            store.tasks.first { $0.id == id }.map { ToodleEntity($0, lists: store.lists) }
        }
    }

    @MainActor
    func entities(matching string: String) async throws -> [ToodleEntity] {
        let store = try shortcutStore()
        return store.tasks.filter {
            !$0.done && (string.isEmpty || $0.title.localizedCaseInsensitiveContains(string))
        }.map { ToodleEntity($0, lists: store.lists) }
    }

    func suggestedEntities() async throws -> [ToodleEntity] {
        try await entities(matching: "")
    }
}

struct ToodleListQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [ToodleListEntity] {
        let lists = try shortcutStore().lists.filter { !$0.isSmart }
        return identifiers.compactMap { id in
            lists.first { $0.id == id }.map { ToodleListEntity(id: $0.id, name: $0.name) }
        }
    }

    @MainActor
    func entities(matching string: String) async throws -> [ToodleListEntity] {
        try shortcutStore().lists.filter {
            !$0.isSmart && (string.isEmpty || $0.name.localizedCaseInsensitiveContains(string))
        }.map { ToodleListEntity(id: $0.id, name: $0.name) }
    }

    func suggestedEntities() async throws -> [ToodleListEntity] {
        try await entities(matching: "")
    }
}
