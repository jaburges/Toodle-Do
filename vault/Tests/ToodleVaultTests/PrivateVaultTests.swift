import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import ToodleVault

final class MemoryStore: VaultKeyStore {
    private let values = Mutex([String: Data]())

    func insert(_ data: Data, account: String) throws {
        try values.withLock {
            guard $0[account] == nil else { throw VaultError.alreadyExists }
            $0[account] = data
        }
    }

    func load(account: String) throws -> Data {
        try values.withLock {
            guard let data = $0[account] else { throw VaultError.denied }
            return data
        }
    }

    func delete(account: String) throws {
        values.withLock { $0[account] = nil }
    }
}

final class Fixture {
    let directory: URL
    let url: URL
    let store = MemoryStore()
    let vault: PrivateVault
    let code: String

    init() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        directory = root.appendingPathComponent(".build/test-vaults/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("test.vault")
        (vault, code) = try PrivateVault.create(at: url, store: store)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

let privateData = Data("""
{"name":"Secret trip","tasks":[{"id":"t1","title":"Plan expedition","done":false,
"notes":"Confidential details","tags":["Sensitive"],"dueDate":"2028-01-01",
"fields":{"medical":"secret value"},"links":[{"objectId":"secret-id"}],"files":["QUJD"]}]}
""".utf8)

@Test func offlineRoundTripAndConflicts() throws {
    let f = try Fixture()
    #expect(try f.vault.listIDs().isEmpty)
    #expect(try f.vault.agents().isEmpty)
    #expect(throws: VaultError.alreadyExists) { try PrivateVault.create(at: f.url, store: f.store) }
    #expect(throws: VaultError.invalidID) { try f.vault.seal(Data(), listID: "../bad") }
    let revision = try f.vault.revision()
    try f.vault.seal(privateData, listID: "a", expectedRevision: revision)
    #expect(throws: VaultError.conflict) { try f.vault.remove(listID: "a", expectedRevision: revision) }
    let binary = Data((0...255).map(UInt8.init))
    try f.vault.seal(binary, listID: "b")
    let reopened = try PrivateVault(at: f.url, store: f.store)
    #expect(try reopened.listIDs() == ["a", "b"])
    #expect(try reopened.open(listID: "a") == privateData)
    #expect(try reopened.open(listID: "b") == binary)
    let snapshot = try SignedFile.read(f.url)
    for value in ["Secret trip", "Plan expedition", "Confidential", "secret-id", "2028-01-01", f.code] {
        #expect(snapshot.body.range(of: Data(value.utf8)) == nil)
    }
    let first = try #require(snapshot.verified(pin: f.vault.vaultFingerprint).lists["a"])
    try reopened.seal(privateData, listID: "a")
    let second = try #require(SignedFile.read(f.url).verified(pin: f.vault.vaultFingerprint).lists["a"])
    #expect(first.ciphertext != second.ciphertext)
    #expect(first.wraps.count == 2)
    try reopened.remove(listID: "b")
    #expect(throws: VaultError.notFound) { try f.vault.open(listID: "b") }
}

@Test func restoreBackupEnrollAndResetTrust() throws {
    let f = try Fixture()
    try f.vault.seal(privateData, listID: "a")
    let fresh = MemoryStore()
    #expect(throws: VaultError.denied) { try PrivateVault(at: f.url, store: fresh) }
    let request = try PrivateVault.prepareDevice(at: f.url, store: fresh)
    #expect(throws: VaultError.denied) { try PrivateVault(at: f.url, store: fresh) }
    try f.vault.enrollDevice(request)
    let second = try PrivateVault(at: f.url, store: fresh)
    #expect(try second.open(listID: "a") == privateData)
    try second.seal(Data([7]), listID: "b")
    let backup = f.directory.appendingPathComponent("restored.vault")
    try FileManager.default.copyItem(at: f.url, to: backup)
    let other = try Fixture()
    #expect(throws: VaultError.invalidVault) {
        try PrivateVault.recover(at: backup, recoveryCode: other.code, store: MemoryStore())
    }
    let restored = try PrivateVault.recover(at: backup, recoveryCode: f.code, store: MemoryStore())
    #expect(try restored.devices().count == 3)
    #expect(try restored.open(listID: "a") == privateData)
    #expect(try restored.open(listID: "b") == Data([7]))
    let replacement = try f.vault.resetTrust()
    #expect(try replacement.vault.devices().count == 1)
    #expect(throws: VaultError.invalidVault) { try second.open(listID: "a") }
    #expect(throws: VaultError.invalidVault) {
        try PrivateVault.recover(at: f.url, recoveryCode: f.code, store: MemoryStore())
    }
    let again = try PrivateVault.recover(at: f.url, recoveryCode: replacement.recoveryCode, store: MemoryStore())
    #expect(try again.open(listID: "a") == privateData)
}

@Test func authenticatedMetadataAndListContext() throws {
    let f = try Fixture()
    try f.vault.seal(privateData, listID: "a")
    let file = try SignedFile.read(f.url)
    let manifest = try file.verified(pin: f.vault.vaultFingerprint)
    let list = try #require(manifest.lists["a"])
    let key = try Hybrid.PrivateKey(integrityCheckedRepresentation: f.store.load(account: "device.\(file.pin)"))
    #expect(throws: (any Error).self) { try list.open(with: key, context: manifest.context("b", pin: file.pin)) }
    var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: f.url)) as? [String: Any])
    var body = file.body
    body[0] ^= 1
    object["body"] = body.base64EncodedString()
    try JSONSerialization.data(withJSONObject: object).write(to: f.url)
    #expect(throws: VaultError.invalidVault) { try f.vault.open(listID: "a") }
    #expect(throws: VaultError.invalidVault) { try f.vault.seal(Data(), listID: "a") }
}
