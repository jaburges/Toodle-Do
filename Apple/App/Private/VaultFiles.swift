import Foundation
import Synchronization
import ToodleVault

// Toodle is a value type. No Store, shared preferences, sync, or system services.
struct PrivateList: Codable, Identifiable, Sendable {
    var schema = 1
    var id = UUID().uuidString
    var name: String
    var tasks: [Toodle] = []
}

struct PrivateSnapshot: Sendable {
    let revision: UInt64
    let lists: [PrivateList]
    let agents: [String: VaultRole]
    let fingerprint: String
    let url: URL
}

enum PrivateFileError: Error {
    case unsupported, tooLarge, wrongPairing
}

/// Staging uses a disposable in-memory key store. No device key or active vault
/// is installed until the owner has confirmed the new recovery code.
private final class PendingVault: VaultKeyStore {
    let url: URL
    private let entries = Mutex([String: Data]())

    init(in directory: URL) {
        url = directory.appendingPathComponent(".pending-\(UUID().uuidString)")
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: url.appendingPathExtension("lock"))
    }

    func load(account: String) throws -> Data {
        try entries.withLock {
            guard let value = $0[account] else { throw VaultError.denied }
            return value
        }
    }

    func insert(_ data: Data, account: String) throws {
        try entries.withLock {
            guard $0[account] == nil else { throw VaultError.alreadyExists }
            $0[account] = data
        }
    }

    func delete(account: String) throws {
        entries.withLock { $0[account] = nil }
    }

    func install(at destination: URL, store: any VaultKeyStore) throws {
        let (account, data) = try entries.withLock {
            guard $0.count == 1, let entry = $0.first else { throw VaultError.invalidVault }
            return entry
        }
        try store.insert(data, account: account)
        do {
            // Same private directory; moveItem refuses to replace an existing destination.
            try FileManager.default.moveItem(at: url, to: destination)
        } catch {
            try? store.delete(account: account)
            throw error
        }
    }
}

actor VaultFiles {
    private let directory: URL
    private let store: any VaultKeyStore
    private var destination: URL { directory.appendingPathComponent("owner.vault") }
    private var pending: PendingVault?
    private var active: PrivateVault?

    init(
        directory: URL = URL.applicationSupportDirectory.appendingPathComponent("ToodlePrivate", isDirectory: true),
        store: any VaultKeyStore = KeychainVaultStore(service: "com.burgess.toodledo.private.v1")
    ) {
        self.directory = directory
        self.store = store
    }

    func load() throws -> PrivateSnapshot? {
        guard FileManager.default.fileExists(atPath: destination.path) else { return nil }
        let vault = try PrivateVault(at: destination, store: store)
        let snapshot = try read(vault)
        active = vault
        return snapshot
    }

    func stage(backup: URL? = nil, code: String = "") throws -> String {
        guard !FileManager.default.fileExists(atPath: destination.path), active == nil else {
            throw VaultError.alreadyExists
        }
        var folder = directory
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let draft = PendingVault(in: folder)
        let newCode: String
        if let backup {
            let encrypted = try Self.importData(backup, limit: 128 * 1024 * 1024)
            #if os(iOS)
            try encrypted.write(to: draft.url, options: [.atomic, .completeFileProtection])
            #else
            try encrypted.write(to: draft.url, options: .atomic)
            #endif
            let restored = try PrivateVault.recover(at: draft.url, recoveryCode: code, store: draft)
            // Never reactivate stale bridge grants or other owners from an old backup.
            let replacement = try restored.resetTrust()
            _ = try read(replacement.vault)
            newCode = replacement.recoveryCode
        } else {
            newCode = try PrivateVault.create(at: draft.url, store: draft).recoveryCode
        }
        pending = draft
        return newCode
    }

    func confirm() throws -> PrivateSnapshot {
        guard let draft = pending else { throw VaultError.unavailable }
        try draft.install(at: destination, store: store)
        pending = nil
        guard let snapshot = try load() else { throw VaultError.unavailable }
        return snapshot
    }

    private func read(_ vault: PrivateVault) throws -> PrivateSnapshot {
        let revision = try vault.revision()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let lists = try vault.listIDs().map { id in
            let list = try decoder.decode(PrivateList.self, from: vault.open(listID: id))
            guard list.schema == 1, list.id == id, Set(list.tasks.map(\.id)).count == list.tasks.count,
                  list.tasks.allSatisfy({ $0.listId == id }) else { throw PrivateFileError.unsupported }
            return list
        }
        let agents = try vault.agents()
        guard try vault.revision() == revision else { throw VaultError.conflict }
        return PrivateSnapshot(
            revision: revision, lists: lists.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
            agents: agents, fingerprint: vault.vaultFingerprint, url: vault.url
        )
    }

    func save(_ list: PrivateList, revision: UInt64) throws -> PrivateSnapshot {
        guard let active else { throw VaultError.denied }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try active.seal(encoder.encode(list), listID: list.id, expectedRevision: revision)
        return try read(active)
    }

    func remove(_ id: String, revision: UInt64) throws -> PrivateSnapshot {
        guard let active else { throw VaultError.denied }
        try active.remove(listID: id, expectedRevision: revision)
        return try read(active)
    }

    func backup() throws -> Data {
        guard let active else { throw VaultError.denied }
        let revision = try active.revision()
        let encrypted = try Data(contentsOf: active.url)
        guard try active.revision() == revision else { throw VaultError.conflict }
        return encrypted
    }

    private static func importData(_ url: URL, limit: Int) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size <= limit else {
            throw PrivateFileError.tooLarge
        }
        let bytes = try Data(contentsOf: url)
        guard bytes.count <= limit else { throw PrivateFileError.tooLarge }
        return bytes
    }

    #if os(macOS)
    func pairing(from url: URL) throws -> PairingRequest {
        let data = try Self.importData(url, limit: 16 * 1024)
        let request = try JSONDecoder().decode(PairingRequest.self, from: data)
        guard let active, request.vaultFingerprint == active.vaultFingerprint,
              let id = request.agentID, id.range(of: #"^[A-Za-z0-9_-]{1,100}\z"#, options: .regularExpression) != nil
        else { throw PrivateFileError.wrongPairing }
        return request
    }

    enum GrantChange: Sendable {
        case approve(PairingRequest, confirmation: String)
        case suspend(String)
        case revoke(String)
    }

    func changeGrant(_ change: GrantChange, revision: UInt64) throws -> PrivateSnapshot {
        guard let active, try active.revision() == revision else { throw VaultError.conflict }
        switch change {
        case let .approve(request, confirmation):
            guard request.confirmation == confirmation else { throw PrivateFileError.wrongPairing }
            try active.grantAgent(request, role: .read)
        case let .suspend(id):
            try active.setRole(.off, for: id)
        case let .revoke(id):
            try active.revokeAgent(id)
        }
        return try read(active)
    }
    #endif
}
