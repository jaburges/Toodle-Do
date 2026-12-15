import Foundation
import Testing
@testable import ToodleVault

private let initialize = Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#.utf8)
private let initialized = Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)
private let toolsList = Data(#"{"jsonrpc":"2.0","id":"x","method":"tools/list"}"#.utf8)
private let readList = Data(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"private_tasks","arguments":{"listID":"a"}}}"#.utf8)

private func response(_ session: inout BridgeSession, _ message: Data) throws -> String {
    let reply = try session.reply(to: message)
    return try String(decoding: #require(reply), as: UTF8.self)
}

@Test func malformedPairingCannotBlockFutureLists() throws {
    let f = try Fixture()
    let request = PairingRequest(vaultFingerprint: f.vault.vaultFingerprint, agentID: "bad", publicKey: Data())
    #expect(throws: (any Error).self) { try f.vault.grantAgent(request, role: .read) }
    #expect(try f.vault.agents().isEmpty)
    try f.vault.seal(privateData, listID: "a")
    #expect(try f.vault.open(listID: "a") == privateData)
}

@Test func defaultDenyAndProjectionOnly() throws {
    let f = try Fixture()
    let bridgeStore = MemoryStore()
    let pair = try BridgeIdentity.pair(at: f.url, agentID: "reader", store: bridgeStore)
    var session = BridgeSession(at: f.url, capability: pair.capability, store: bridgeStore)
    #expect(throws: VaultError.denied) { try session.reply(to: initialize) }
    try f.vault.seal(privateData, listID: "a")
    let request = try JSONDecoder().decode(PairingRequest.self, from: JSONEncoder().encode(pair.request))
    #expect(request.confirmation == pair.request.confirmation)
    #expect(throws: VaultError.denied) { try f.vault.enrollDevice(request) }
    #expect(throws: VaultError.denied) { try f.vault.grantAgent(request, role: .off) }
    try f.vault.grantAgent(request, role: .read)
    #expect(try response(&session, initialize).contains("2025-06-18"))
    #expect(try response(&session, readList).contains("-32601"))
    #expect(try session.reply(to: initialized) == nil)
    let tools = try response(&session, toolsList)
    #expect(tools.contains("private_lists") && tools.contains("private_tasks"))
    let reply = try response(&session, readList)
    #expect(reply.contains("Plan expedition") && reply.contains("false"))
    for value in ["Secret trip", "Confidential", "Sensitive", "secret-id", "2028-01-01", "QUJD", "secret value",
                  "privateKey", "publicKey", "wraps", f.code, pair.capability.base64EncodedString()] {
        #expect(!reply.contains(value))
    }
    let write = Data(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"delete_task","arguments":{"listID":"a"}}}"#.utf8)
    let extra = Data(#"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"private_tasks","arguments":{"listID":"a","agentID":"other"}}}"#.utf8)
    #expect(try response(&session, write).contains("-32602"))
    #expect(try response(&session, extra).contains("-32602"))
    try f.vault.setRole(.write, for: "reader")
    #expect(try response(&session, write).contains("-32602"))
    #expect(try f.vault.open(listID: "a") == privateData)
    try f.vault.setRole(.off, for: "reader")
    #expect(throws: VaultError.denied) { try session.reply(to: readList) }
    let manifest = try SignedFile.read(f.url).verified(pin: f.vault.vaultFingerprint)
    #expect(manifest.lists["a"]?.wraps[fingerprint(pair.request.publicKey)] == nil)
}

@Test func independentIdentitiesFutureListsAndRevocation() throws {
    let f = try Fixture()
    let store = MemoryStore()
    let a = try BridgeIdentity.pair(at: f.url, agentID: "alpha", store: store)
    let b = try BridgeIdentity.pair(at: f.url, agentID: "beta", store: store)
    #expect(a.request.publicKey != b.request.publicKey)
    try f.vault.grantAgent(a.request, role: .suggest)
    try f.vault.grantAgent(b.request, role: .read)
    var first = BridgeSession(at: f.url, capability: a.capability, store: store)
    var second = BridgeSession(at: f.url, capability: b.capability, store: store)
    _ = try first.reply(to: initialize)
    _ = try first.reply(to: initialized)
    _ = try second.reply(to: initialize)
    _ = try second.reply(to: initialized)
    try f.vault.seal(privateData, listID: "a")
    #expect(try response(&first, readList).contains("Plan expedition"))
    #expect(try response(&second, readList).contains("Plan expedition"))
    let pin = f.vault.vaultFingerprint
    let before = try SignedFile.read(f.url).verified(pin: pin)
    let key = try Hybrid.PrivateKey(integrityCheckedRepresentation: BridgeIdentity.load(a.capability, store: store).privateKey)
    #expect(throws: VaultError.denied) { try before.signer(for: key, pin: pin) }
    try f.vault.revokeAgent("alpha")
    let after = try SignedFile.read(f.url).verified(pin: pin)
    #expect(after.agents["alpha"] == nil)
    #expect(after.lists["a"]?.wraps[fingerprint(a.request.publicKey)] == nil)
    #expect(after.lists["a"]?.ciphertext != before.lists["a"]?.ciphertext)
    #expect(throws: VaultError.denied) { try first.reply(to: readList) }
    #expect(try response(&second, readList).contains("Plan expedition"))
    try f.vault.seal(privateData, listID: "later")
    let future = try SignedFile.read(f.url).verified(pin: pin)
    #expect(future.lists["later"]?.wraps[fingerprint(a.request.publicKey)] == nil)
    let replacement = try BridgeIdentity.pair(at: f.url, agentID: "alpha", store: store)
    try f.vault.grantAgent(replacement.request, role: .read)
    #expect(throws: VaultError.denied) { try first.reply(to: toolsList) }
    try BridgeIdentity.forget(b.capability, store: store)
    #expect(throws: VaultError.denied) { try second.reply(to: readList) }
}

@Test func missingOrSubstitutedSnapshotFailsClosed() throws {
    let f = try Fixture()
    let other = try Fixture()
    let store = MemoryStore()
    let pair = try BridgeIdentity.pair(at: f.url, agentID: "test", store: store)
    #expect(throws: VaultError.denied) { try other.vault.grantAgent(pair.request, role: .read) }
    try f.vault.grantAgent(pair.request, role: .read)
    var session = BridgeSession(at: f.url, capability: pair.capability, store: store)
    _ = try session.reply(to: initialize)
    _ = try session.reply(to: initialized)
    try FileManager.default.removeItem(at: f.url)
    #expect(throws: (any Error).self) { try session.reply(to: toolsList) }
    try FileManager.default.copyItem(at: other.url, to: f.url)
    #expect(throws: VaultError.invalidVault) { try session.reply(to: toolsList) }
}

#if os(macOS)
@Test func stdioFramingAndBoundPath() throws {
    let f = try Fixture()
    let store = MemoryStore()
    let pair = try BridgeIdentity.pair(at: f.url, agentID: "desktop", store: store)
    try f.vault.grantAgent(pair.request, role: .read)
    try f.vault.seal(privateData, listID: "a")
    let backup = f.directory.appendingPathComponent("archive.vault")
    try FileManager.default.copyItem(at: f.url, to: backup)
    var redirected = BridgeSession(at: backup, capability: pair.capability, store: store)
    #expect(throws: VaultError.denied) { try redirected.reply(to: initialize) }
    var session = BridgeSession(at: f.url, capability: pair.capability, store: store)
    let input = Pipe()
    let output = Pipe()
    for message in [initialize, initialized, toolsList, readList] {
        try input.fileHandleForWriting.write(contentsOf: message + Data([10]))
    }
    try input.fileHandleForWriting.close()
    try session.serve(input: input.fileHandleForReading, output: output.fileHandleForWriting)
    try output.fileHandleForWriting.close()
    let lines = try output.fileHandleForReading.readToEnd()?.split(separator: 10) ?? []
    #expect(lines.count == 3)
    let results = try lines.map { try JSONSerialization.jsonObject(with: Data($0)) as? [String: Any] }
    #expect(results.allSatisfy { $0?["result"] != nil })
    #expect(lines.last.map { String(decoding: $0, as: UTF8.self).contains("Plan expedition") } == true)
}
#endif
