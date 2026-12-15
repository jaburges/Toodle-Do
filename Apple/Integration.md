# Apple module boundaries

App targets compile `Shared/` and `App/` recursively. Widget target compiles
`Shared/` and `Widget/`. Native SwiftUI on iOS 26 and macOS 26. Swift 5 language
mode, no default actor isolation. `ToodleVault` local SPM product linked in apps only.
Bundle `com.burgess.toodledo` (multiplatform), widget `.widgets`, App Group
`group.com.burgess.toodledo` for iOS app + widget, URL scheme `toodledo`.
The checked-in Xcode project is generated from `project.yml`.

`Shared/Models.swift` is authoritative. API dates use `.iso8601`. A separate
file in `Shared/` defines `enum WidgetSnapshot` with
`static func publish(_ tasks: [Toodle])` (synchronous, no-op on macOS).

`App/Store/` defines `@MainActor final class Store: ObservableObject`:

- `static let shared: Store` (app, App Intents); observable `lists: [ToodleList]`,
  `tasks: [Toodle]`, `fields: [FieldDefinition]`, `var error: String?` settable,
  `var connected: Bool`, `var syncing: Bool`, `var pendingCount: Int`.
- `@discardableResult func save(_ item: Toodle) -> Bool` and overloads for
  `ToodleList`, `FieldDefinition`. Same overloads for `delete(_:) -> Bool`.
  Synchronous local changes. On failure set error and return false.
- `func sync() async`, `func connect(url: String, token: String) async`,
  `func disconnect()`, `var serverURL: String`, `var conflicts: [SyncConflict]`
  where each `SyncConflict: Identifiable` exposes `summary: String`;
  `func resolve(_ conflict: SyncConflict, keepMine: Bool)`.
- Admin API `func request(_ method: String, _ path: String, body: Data? = nil) async throws -> Data`
  where path is e.g. `/v1/agents`, enforces safe configured base URL, no token forwarding to redirects.
- After loading/changing ordinary tasks, publish the widget snapshot. Call
  `await ReminderService.shared.reconcile(tasks)` from app layer, not Store.

`App/System/` defines `@MainActor final class ReminderService` with
`static let shared`, `func reconcile(_ tasks: [Toodle]) async`,
`func setAppleReminder(_ enabled: Bool, for task: Toodle) async throws`,
`func usesAppleReminder(_ task: Toodle) -> Bool`,
`func requestNotifications() async throws -> Bool`.
Default list via `UserDefaults.standard.string(forKey: "defaultList") ?? "personal"`.
Notification preference key `notificationsEnabled` Bool, off by default.
App deep links `toodledo://task/<id>`, `toodledo://today`, `toodledo://add`.
Widget completion requests consumed via `WidgetSnapshot.consume()` returning
`[String]` task IDs when app becomes active, only if needed. Widgets never access
tokens, vault data or full task notes.

`App/Editors/` defines `TaskEditor(task: Toodle)` and `FieldsView()` (presented
as sheets, each owns NavigationStack, uses `@EnvironmentObject var store: Store`).
`App/Private/` defines `VaultView()` with its own NavigationStack, isolated
from all ordinary persistence and automation. Native private bridge grants are
separate local identities, never silently derived from server agent names.
