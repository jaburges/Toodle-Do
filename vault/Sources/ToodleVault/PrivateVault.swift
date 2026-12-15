import CryptoKit
import Foundation

public enum VaultRole: String, Codable, Sendable {
    case off, read, suggest, write
}

struct AgentGrant: Codable {
    let publicKey: Data
    var role: VaultRole
    var enabled: Bool { role != .off }
}

/// Only public material. Confirm this fingerprint on both endpoints before enrollment.
public struct PairingRequest: Codable, Sendable {
    public let vaultFingerprint: String
    public let agentID: String?
    let publicKey: Data

    public var confirmation: String {
        fingerprint(Data("ToodleVault/1/\(vaultFingerprint)/\(agentID ?? "")/".utf8) + publicKey)
    }
}

/// A local, opt-in encrypted snapshot. No sync, network, UI, or plaintext cache.
public struct PrivateVault: Sendable {
    public let url: URL
    public let vaultFingerprint: String
    public let deviceFingerprint: String
    private let store: any VaultKeyStore

    private static func account(_ pin: String) -> String { "device.\(pin)" }

    private init(url: URL, pin: String, key: Hybrid.PrivateKey, store: any VaultKeyStore) {
        self.url = url
        self.vaultFingerprint = pin
        self.deviceFingerprint = fingerprint(key.publicKey.rawRepresentation)
        self.store = store
    }

    public init(at url: URL, store: any VaultKeyStore = KeychainVaultStore()) throws {
        self = try locked(url) {
            let file = try SignedFile.read(url)
            let manifest = try file.verified(pin: file.pin)
            let key = try Hybrid.PrivateKey(integrityCheckedRepresentation: store.load(account: Self.account(file.pin)))
            _ = try manifest.signer(for: key, pin: file.pin)
            return Self(url: url, pin: file.pin, key: key, store: store)
        }
    }

    /// The caller must store the returned recovery code offline. It is never saved to the snapshot.
    public static func create(
        at url: URL, store: any VaultKeyStore = KeychainVaultStore()
    ) throws -> (vault: Self, recoveryCode: String) {
        try locked(url, exclusive: true) {
            guard !FileManager.default.fileExists(atPath: url.path) else { throw VaultError.alreadyExists }
            return try initialize(at: url, store: store)
        }
    }

    private static func initialize(
        at url: URL, store: any VaultKeyStore, replacing old: (Manifest, Hybrid.PrivateKey, String)? = nil
    ) throws -> (vault: Self, recoveryCode: String) {
        let signer = Signing.PrivateKey()
        let pin = fingerprint(signer.publicKey.rawRepresentation)
        let device = try Hybrid.PrivateKey.generate()
        let recovery = try Hybrid.PrivateKey.generate()
        let vault = Self(url: url, pin: pin, key: device, store: store)
        var manifest = try Manifest(
            version: 1, revision: 1,
            recovery: Owner(publicKey: recovery.publicKey.rawRepresentation, signer: signer),
            devices: [vault.deviceFingerprint: Owner(publicKey: device.publicKey.rawRepresentation, signer: signer)],
            agents: [:], lists: [:]
        )
        if let (previous, key, previousPin) = old {
            for (id, list) in previous.lists {
                let bytes = try list.open(with: key, context: previous.context(id, pin: previousPin))
                try manifest.seal(bytes, listID: id, pin: pin)
            }
        }
        let file = try SignedFile(manifest, signer: signer)
        try install(device, pin: pin, store: store) { try file.write(to: url) }
        let code = "TD1.\(pin).\(recovery.integrityCheckedRepresentation.base64EncodedString())"
        return (vault, code)
    }

    private static func install(
        _ key: Hybrid.PrivateKey, pin: String, store: any VaultKeyStore, then action: () throws -> Void
    ) throws {
        let slot = account(pin)
        try store.insert(key.integrityCheckedRepresentation, account: slot)
        do { try action() } catch {
            try? store.delete(account: slot)
            throw error
        }
    }

    /// Restore a trusted encrypted backup onto a fresh device; retain existing recipients.
    public static func recover(
        at url: URL, recoveryCode: String, store: any VaultKeyStore = KeychainVaultStore()
    ) throws -> Self {
        let parts = recoveryCode.components(separatedBy: ".")
        guard parts.count == 3, parts[0] == "TD1",
              let bytes = Data(base64Encoded: parts[2]) else { throw VaultError.invalidVault }
        let recovery = try Hybrid.PrivateKey(integrityCheckedRepresentation: bytes)
        let pin = parts[1]
        return try locked(url, exclusive: true) {
            var manifest = try SignedFile.read(url).verified(pin: pin)
            guard recovery.publicKey.rawRepresentation == manifest.recovery.publicKey else { throw VaultError.denied }
            let signer = try manifest.signer(for: recovery, pin: pin)
            let device = try Hybrid.PrivateKey.generate()
            let vault = Self(url: url, pin: pin, key: device, store: store)
            manifest.devices[vault.deviceFingerprint] = try Owner(publicKey: device.publicKey.rawRepresentation, signer: signer)
            try manifest.rotateAll(with: recovery, pin: pin)
            manifest.revision += 1
            let file = try SignedFile(manifest, signer: signer)
            try install(device, pin: pin, store: store) { try file.write(to: url) }
            return vault
        }
    }

    /// On the second device, using an owner-verified copy of the snapshot.
    public static func prepareDevice(
        at url: URL, store: any VaultKeyStore = KeychainVaultStore()
    ) throws -> PairingRequest {
        try locked(url) {
            let file = try SignedFile.read(url)
            _ = try file.verified(pin: file.pin)
            let key = try Hybrid.PrivateKey.generate()
            try store.insert(key.integrityCheckedRepresentation, account: account(file.pin))
            return PairingRequest(vaultFingerprint: file.pin, agentID: nil, publicKey: key.publicKey.rawRepresentation)
        }
    }

    private func read() throws -> (Manifest, Hybrid.PrivateKey) {
        let manifest = try SignedFile.read(url).verified(pin: vaultFingerprint)
        let key = try Hybrid.PrivateKey(integrityCheckedRepresentation: store.load(account: Self.account(vaultFingerprint)))
        guard fingerprint(key.publicKey.rawRepresentation) == deviceFingerprint,
              manifest.devices[deviceFingerprint] != nil else { throw VaultError.denied }
        return (manifest, key)
    }

    private func update(
        expectedRevision: UInt64? = nil,
        _ action: (inout Manifest, Hybrid.PrivateKey, Signing.PrivateKey) throws -> Void
    ) throws {
        try locked(url, exclusive: true) {
            var (state, key) = try read()
            if let expectedRevision, state.revision != expectedRevision { throw VaultError.conflict }
            let signer = try state.signer(for: key, pin: vaultFingerprint)
            try action(&state, key, signer)
            state.revision += 1
            try SignedFile(state, signer: signer).write(to: url)
        }
    }

    public func revision() throws -> UInt64 { try locked(url) { try read().0.revision } }
    public func listIDs() throws -> [String] { try locked(url) { try read().0.lists.keys.sorted() } }
    public func devices() throws -> [String] { try locked(url) { try read().0.devices.keys.sorted() } }
    public func agents() throws -> [String: VaultRole] { try locked(url) { try read().0.agents.mapValues(\.role) } }

    public func seal(_ data: Data, listID: String, expectedRevision: UInt64? = nil) throws {
        try validateID(listID)
        try update(expectedRevision: expectedRevision) { state, _, _ in
            try state.seal(data, listID: listID, pin: vaultFingerprint)
        }
    }

    public func open(listID: String) throws -> Data {
        try validateID(listID)
        return try locked(url) {
            let (state, device) = try read()
            guard let list = state.lists[listID] else { throw VaultError.notFound }
            return try list.open(with: device, context: state.context(listID, pin: vaultFingerprint))
        }
    }

    public func remove(listID: String, expectedRevision: UInt64? = nil) throws {
        try update(expectedRevision: expectedRevision) { state, _, _ in
            guard state.lists.removeValue(forKey: listID) != nil else { throw VaultError.notFound }
        }
    }

    public func enrollDevice(_ request: PairingRequest) throws {
        guard request.agentID == nil, request.vaultFingerprint == vaultFingerprint else { throw VaultError.denied }
        try update { state, key, signer in
            let id = fingerprint(request.publicKey)
            guard state.devices[id] == nil, request.publicKey != state.recovery.publicKey,
                  !state.agents.values.contains(where: { $0.publicKey == request.publicKey })
            else { throw VaultError.alreadyExists }
            state.devices[id] = try Owner(publicKey: request.publicKey, signer: signer)
            try state.rotateAll(with: key, pin: vaultFingerprint)
        }
    }

    /// Explicit encrypted access, independent of ordinary server permissions. No implicit enrollment.
    public func grantAgent(_ request: PairingRequest, role: VaultRole) throws {
        guard let id = request.agentID, request.vaultFingerprint == vaultFingerprint,
              role != .off else { throw VaultError.denied }
        try validateID(id)
        // Validate even when the vault is empty and no HPKE wraps will be created yet.
        _ = try Hybrid.PublicKey(rawRepresentation: request.publicKey)
        try update { state, key, _ in
            guard state.agents[id] == nil, state.devices[fingerprint(request.publicKey)] == nil,
                  request.publicKey != state.recovery.publicKey,
                  !state.agents.values.contains(where: { $0.publicKey == request.publicKey })
            else { throw VaultError.alreadyExists }
            state.agents[id] = AgentGrant(publicKey: request.publicKey, role: role)
            try state.rotateAll(with: key, pin: vaultFingerprint)
        }
    }

    public func setRole(_ role: VaultRole, for agentID: String) throws {
        try update { state, key, _ in
            guard let prior = state.agents[agentID] else { throw VaultError.notFound }
            state.agents[agentID]?.role = role
            if prior.enabled != (role != .off) {
                try state.rotateAll(with: key, pin: vaultFingerprint)
            }
        }
    }

    public func revokeAgent(_ agentID: String) throws {
        try update { state, key, _ in
            guard state.agents.removeValue(forKey: agentID) != nil else { throw VaultError.notFound }
            try state.rotateAll(with: key, pin: vaultFingerprint)
        }
    }

    /// Device loss: revoke ALL other devices, agents and the previous recovery code.
    /// Keep the replacement code offline and explicitly re-enroll any remaining trusted peers.
    public func resetTrust() throws -> (vault: Self, recoveryCode: String) {
        try locked(url, exclusive: true) {
            let (state, device) = try read()
            let replacement = try Self.initialize(at: url, store: store, replacing: (state, device, vaultFingerprint))
            try? store.delete(account: Self.account(vaultFingerprint))
            return replacement
        }
    }
}
