import Combine
import Foundation

@MainActor
final class Store: ObservableObject {
    static let shared = Store(
        directory: URL.applicationSupportDirectory.appending(path: "ToodleDo", directoryHint: .isDirectory),
        publish: WidgetSnapshot.publish
    )

    @Published private var state = OfflineState()
    @Published private var client: SyncClient?
    @Published private(set) var syncing = false
    @Published var error: String?

    var lists: [ToodleList] { state.lists }
    var tasks: [Toodle] { state.tasks }
    var fields: [FieldDefinition] { state.fields }
    var connected: Bool { client != nil }
    var usesAccess: Bool { client?.usesAccess == true }
    var pendingCount: Int { state.pending.count }
    var serverURL: String { state.endpoint ?? "" }
    var conflicts: [SyncConflict] { state.conflict.map { [$0] } ?? [] }

    private let file: URL
    private let credentials: any StoreCredentials
    private let transport: SyncClient.Transport
    private let publish: ([Toodle]) -> Void
    private var generation = UUID()
    private(set) var loadFailed = false

    init(directory: URL, credentials: any StoreCredentials = KeychainCredentials(),
         transport: @escaping SyncClient.Transport = SyncClient.send,
         publish: @escaping ([Toodle]) -> Void = { _ in }) {
        file = directory.appending(path: "ordinary-v1.json")
        self.credentials = credentials
        self.transport = transport
        self.publish = publish
        do {
            do {
                let loaded = try Wire.decode(OfflineState.self, Data(contentsOf: file))
                guard loaded.pending.allSatisfy({ $0.previous != nil || $0.desired != nil }),
                      loaded.conflict == nil || loaded.conflict?.id == loaded.pending.first?.id else {
                    throw StoreError("Invalid sync queue.")
                }
                state = loaded
            } catch CocoaError.fileReadNoSuchFile {
                try write(state)
            }
        } catch {
            loadFailed = true
            self.error = "Cannot open local tasks. \(error.localizedDescription)"
            return
        }
        publish(tasks)
        do {
            if state.reconnect, let endpoint = state.endpoint, let token = try credentials.token(for: endpoint) {
                let access = try credentials.access(for: endpoint)
                client = try SyncClient(url: endpoint, token: token, access: access, transport: transport)
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func write(_ next: OfflineState) throws {
        guard !loadFailed else { throw StoreError("Local storage is unavailable. Reopen the app before editing.") }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Wire.encode(next).write(to: file, options: .atomic)
    }

    private func commit(_ next: OfflineState) throws {
        try write(next)
        let changed = tasks != next.tasks
        state = next
        if changed { publish(tasks) }
    }

    @discardableResult func save(_ item: Toodle) -> Bool { edit(.task(item)) }
    @discardableResult func save(_ item: ToodleList) -> Bool { edit(.list(item)) }
    @discardableResult func save(_ item: FieldDefinition) -> Bool { edit(.field(item)) }
    @discardableResult func delete(_ item: Toodle) -> Bool { edit(.task(item), deleting: true) }
    @discardableResult func delete(_ item: ToodleList) -> Bool { edit(.list(item), deleting: true) }
    @discardableResult func delete(_ item: FieldDefinition) -> Bool { edit(.field(item), deleting: true) }

    private func edit(_ row: Row, deleting: Bool = false) -> Bool {
        do {
            var next = state
            // Match server precision before comparing dates and journaling a PATCH.
            let normalized = try Wire.decode(Row.self, Wire.encode(row))
            try next.edit(normalized, deleting: deleting)
            try commit(next)
            scheduleSync()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func resolve(_ conflict: SyncConflict, keepMine: Bool) {
        guard conflict.id == state.conflict?.id else { return }
        do {
            var next = state
            try next.resolve(conflict.id, keepMine: keepMine)
            try commit(next)
            scheduleSync()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func scheduleSync() {
        guard connected, !syncing, state.conflict == nil else { return }
        Task { await sync() }
    }

    func disconnect() {
        generation = UUID()
        syncing = false
        client = nil
        guard let endpoint = state.endpoint else { return }
        do {
            var next = state
            next.reconnect = false
            try commit(next)
        } catch {
            self.error = error.localizedDescription
        }
        do {
            try credentials.setToken(nil, for: endpoint)
            try credentials.setAccess(nil, for: endpoint)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func connect(url: String, token: String, accessID: String = "", accessSecret: String = "") async {
        guard !loadFailed else { error = "Reopen the local store before connecting."; return }
        guard !syncing else { error = "Please wait for sync to finish."; return }
        syncing = true
        let session = generation
        defer { if session == generation { syncing = false } }
        do {
            let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
            let access = try AccessToken.parse(id: accessID, secret: accessSecret)
            let candidate = try SyncClient(url: url, token: token, access: access, transport: transport)
            let switching = state.endpoint != nil && serverURL != candidate.endpoint
            let boundError = StoreError("Sync pending changes to \(serverURL) before switching servers.")
            if switching && pendingCount > 0 { throw boundError }
            if switching && connected { throw StoreError("Disconnect before changing servers.") }
            // Test owner access before binding any unassigned offline work.
            struct Agent: Decodable { var id: String }
            let agents = try await candidate.request("GET", "/v1/agents")
            try check(session)
            _ = try Wire.decode([Agent].self, agents)
            var next: OfflineState
            if switching {
                next = try await snapshot(candidate, session)
                try check(session)
                guard pendingCount == 0 else { throw boundError }
            } else {
                next = state
                next.endpoint = candidate.endpoint
                next.reconnect = true
            }
            try credentials.setToken(token, for: candidate.endpoint)
            do {
                try credentials.setAccess(access, for: candidate.endpoint)
                try commit(next)
            } catch {
                if switching || state.endpoint == nil {
                    try? credentials.setToken(nil, for: candidate.endpoint)
                    try? credentials.setAccess(nil, for: candidate.endpoint)
                }
                throw error
            }
            client = candidate
            error = nil
            if !switching { try await synchronize(candidate, session) }
        } catch {
            if session == generation { self.error = error.localizedDescription }
        }
    }

    /// Adds, replaces or (with blank fields) removes the Cloudflare Access service token
    /// without disconnecting, then syncs to check it.
    func updateAccess(id: String, secret: String) async {
        guard let client else { error = "Connect to a sync server first."; return }
        guard !syncing else { error = "Please wait for sync to finish."; return }
        do {
            let access = try AccessToken.parse(id: id, secret: secret)
            try credentials.setAccess(access, for: client.endpoint)
            self.client = client.with(access: access)
            error = nil
        } catch {
            self.error = error.localizedDescription
            return
        }
        await sync()
    }

    func request(_ method: String, _ path: String, body: Data? = nil) async throws -> Data {
        guard let client else { throw StoreError("Connect to a sync server first.") }
        let session = generation
        let data = try await client.request(method, path, body: body)
        try check(session)
        return data
    }

    func sync() async {
        guard let client, !syncing, state.conflict == nil else { return }
        syncing = true
        let session = generation
        defer { if session == generation { syncing = false } }
        do {
            try await synchronize(client, session)
            error = nil
        } catch {
            if session == generation { self.error = error.localizedDescription }
        }
    }

    private func check(_ session: UUID) throws {
        guard generation == session else { throw CancellationError() }
        try Task.checkCancellation()
    }

    private func synchronize(_ client: SyncClient, _ session: UUID) async throws {
        while state.conflict == nil {
            try check(session)
            if let head = state.pending.first {
                do {
                    let data = try await client.request(head.method, head.path, body: head.body(),
                                                        version: head.previous?.record.version, key: head.id)
                    try check(session)
                    if let desired = head.desired {
                        let saved = try desired.decodeResponse(data)
                        guard saved.record.version == desired.record.version else {
                            throw StoreError("Unexpected server version. Kept this change for retry.")
                        }
                    } else if !data.isEmpty {
                        throw StoreError("Unexpected deletion response.")
                    }
                    // Never install a response over later optimistic changes. Only
                    // retire this exact action, from the current (not captured) state.
                    guard state.pending.first?.id == head.id else { return }
                    var next = state
                    next.pending.removeFirst()
                    try commit(next)
                } catch let failure as HTTPFailure where [404, 409, 412, 422].contains(failure.status) {
                    try check(session)
                    try await recordConflict(head, failure, client, session)
                }
            } else {
                let fresh = try await snapshot(client, session)
                try check(session)
                // Local edits could have arrived during ANY of the three GETs.
                guard state.pending.isEmpty else { continue }
                try commit(fresh)
                return
            }
        }
    }

    private func recordConflict(_ head: Mutation, _ failure: HTTPFailure,
                                _ client: SyncClient, _ session: UUID) async throws {
        let remote: Row?
        do {
            let data = try await client.request("GET", head.target.path)
            remote = try head.target.decodeResponse(data)
        } catch let failure as HTTPFailure where failure.status == 404 {
            remote = nil
        }
        try check(session)
        guard state.pending.first?.id == head.id else { return }
        let target = head.target
        let server = remote.map { "Server: \($0.name) (v\($0.record.version))." } ?? "No server copy."
        let action = head.method == "DELETE" ? "Delete " : ""
        let summary = "\(action)\(target.name): \(failure.detail). \(server) Using the server discards all pending changes to this record."
        var next = state
        next.conflict = SyncConflict(id: head.id, summary: summary, remote: remote,
                                     retiredID: remote == nil && (head.previous != nil || failure.detail == "record ID already used"))
        try commit(next)
    }

    private func snapshot(_ client: SyncClient, _ session: UUID) async throws -> OfflineState {
        func fetch<T: Record>(_ type: T.Type) async throws -> [T] {
            try check(session)
            let data = try await client.request("GET", "/v1/\(T.collection)")
            try check(session)
            let rows = try Wire.decode([T].self, data)
            guard rows.allSatisfy({ Wire.validID($0.id) && $0.version > 0 && $0.version < Int.max }),
                  Set(rows.map(\.id)).count == rows.count else { throw StoreError("Invalid \(T.collection) response.") }
            return rows
        }

        var result = OfflineState(endpoint: client.endpoint, reconnect: true)
        result.lists = try await fetch(ToodleList.self)
        result.fields = try await fetch(FieldDefinition.self)
        result.tasks = try await fetch(Toodle.self)
        let listIDs = Set(result.lists.map(\.id))
        let fieldIDs = Set(result.fields.map(\.id))
        guard !result.lists.contains(where: \.isSmart),
              result.tasks.allSatisfy({ listIDs.contains($0.listId) && fieldIDs.isSuperset(of: $0.fields.keys) }) else {
            throw StoreError("Inconsistent server records. Please sync again.")
        }
        return result
    }
}
