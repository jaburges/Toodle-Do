import CryptoKit
import Foundation

/// The launcher owns a random local capability, not a vault key. No agent ID from MCP
/// arguments is ever used to identify the caller. The keychain item alone is insufficient.
package struct BridgeIdentity: Codable {
    let agentID: String
    let pin: String
    let snapshotPath: String
    let privateKey: Data

    static func account(_ capability: Data) -> String { "bridge.\(fingerprint(capability))" }

    package static func pair(
        at url: URL, agentID: String, store: any VaultKeyStore
    ) throws -> (request: PairingRequest, capability: Data) {
        try validateID(agentID)
        let file = try locked(url) { try SignedFile.read(url) }
        _ = try file.verified(pin: file.pin)
        let key = try Hybrid.PrivateKey.generate()
        let identity = Self(
            agentID: agentID, pin: file.pin, snapshotPath: url.standardizedFileURL.path,
            privateKey: key.integrityCheckedRepresentation
        )
        let launchKey = SymmetricKey(size: .bits256)
        let capability = launchKey.withUnsafeBytes { Data($0) }
        guard let protected = try AES.GCM.seal(JSONEncoder().encode(identity), using: launchKey).combined
        else { throw VaultError.unavailable }
        try store.insert(protected, account: account(capability))
        return (
            PairingRequest(vaultFingerprint: file.pin, agentID: agentID, publicKey: key.publicKey.rawRepresentation),
            capability
        )
    }

    static func load(_ capability: Data, store: any VaultKeyStore) throws -> Self {
        guard capability.count == 32 else { throw VaultError.denied }
        let item = try store.load(account: account(capability))
        let bytes = try AES.GCM.open(AES.GCM.SealedBox(combined: item), using: SymmetricKey(data: capability))
        return try JSONDecoder().decode(Self.self, from: bytes)
    }

    package static func forget(_ capability: Data, store: any VaultKeyStore) throws {
        _ = try load(capability, store: store)
        try store.delete(account: account(capability))
    }
}

private struct TaskPage: Decodable {
    struct Task: Codable {
        let id: String
        let title: String
        let done: Bool
    }
    let tasks: [Task]
}

/// A single stdio connection. Deliberately no retained recipient key, content key or plaintext.
package struct BridgeSession {
    private let url: URL
    private let capability: Data
    private let store: any VaultKeyStore
    private enum Phase { case initial, negotiating, ready }
    private var phase = Phase.initial

    package init(at url: URL, capability: Data, store: any VaultKeyStore) {
        self.url = url
        self.capability = capability
        self.store = store
    }

    #if os(macOS)
    package mutating func serve(input: FileHandle, output: FileHandle) throws {
        var line = Data()
        while true {
            let chunk = input.availableData
            if chunk.isEmpty { return }
            for byte in chunk {
                if byte == 10 {
                    try autoreleasepool {
                        if var response = try reply(to: line) {
                            response.append(10)
                            try output.write(contentsOf: response)
                        }
                    }
                    line.removeAll(keepingCapacity: true)
                } else {
                    guard line.count < 65_536 else { throw VaultError.denied }
                    line.append(byte)
                }
            }
        }
    }
    #endif

    /// Throwing means the transport MUST close (including a denied or unavailable vault).
    package mutating func reply(to line: Data) throws -> Data? {
        guard line.count <= 65_536 else { throw VaultError.denied }
        let fileURL = url
        let identity = try BridgeIdentity.load(capability, store: store)
        guard fileURL.standardizedFileURL.path == identity.snapshotPath else { throw VaultError.denied }
        return try locked(fileURL) {
            let state = try SignedFile.read(fileURL).verified(pin: identity.pin)
            let key = try Hybrid.PrivateKey(integrityCheckedRepresentation: identity.privateKey)
            guard let grant = state.agents[identity.agentID], grant.enabled,
                  grant.publicKey == key.publicKey.rawRepresentation else { throw VaultError.denied }
            return try handle(line, state: state, key: key, pin: identity.pin)
        }
    }

    private typealias Object = [String: Any]

    private mutating func handle(
        _ line: Data, state: Manifest, key: Hybrid.PrivateKey, pin: String
    ) throws -> Data? {
        guard let message = try? JSONSerialization.jsonObject(with: line) as? Object else {
            return try error(NSNull(), -32700, "Parse error")
        }
        guard message["jsonrpc"] as? String == "2.0", let method = message["method"] as? String else {
            return try error(NSNull(), -32600, "Invalid request")
        }
        guard let id = message["id"] else {
            if method == "notifications/initialized", phase == .negotiating { phase = .ready }
            return nil
        }
        guard id is String || (id is Int && CFGetTypeID(id as CFTypeRef) != CFBooleanGetTypeID()) else {
            return try error(NSNull(), -32600, "Invalid request")
        }
        let params = message["params"] as? Object ?? [:]
        let result: Object
        switch method {
        case "ping":
            result = [:]
        case "initialize" where phase == .initial:
            let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
            let version = params["protocolVersion"] as? String ?? ""
            result = [
                "protocolVersion": versions.contains(version) ? version : versions[0],
                "capabilities": ["tools": [:] as Object],
                "serverInfo": ["name": "toodle-vault", "version": "1.0.0"],
            ]
            phase = .negotiating
        case "tools/list" where phase == .ready:
            result = ["tools": tools]
        case "tools/call" where phase == .ready:
            guard let name = params["name"] as? String,
                  let args = (params["arguments"] ?? Object()) as? Object else {
                return try error(id, -32602, "Invalid arguments")
            }
            do {
                let page = try call(name, args: args, state: state, key: key, pin: pin)
                result = ["content": [["type": "text", "text": String(decoding: page, as: UTF8.self)]]]
            } catch {
                // Do not include arbitrary payloads, secrets or decoder diagnostics in errors.
                return try self.error(id, -32602, "Unavailable tool, list or arguments")
            }
        default:
            return try error(id, -32601, "Unavailable method")
        }
        return try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func error(_ id: Any, _ code: Int, _ message: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message] as Object,
        ])
    }

    private var tools: [Object] {
        let offset = ["type": "integer", "minimum": 0] as Object
        let listID = ["type": "string", "pattern": "^[A-Za-z0-9_-]{1,100}$"]
        return [
            [
                "name": "private_lists", "description": "Read up to 50 private list IDs, sorted by ID.",
                "inputSchema": ["type": "object", "additionalProperties": false, "properties": ["offset": offset]] as Object,
            ],
            [
                "name": "private_tasks", "description": "Read up to 50 task IDs, titles and completion states.",
                "inputSchema": [
                    "type": "object", "additionalProperties": false, "required": ["listID"],
                    "properties": ["listID": listID, "offset": offset] as Object,
                ] as Object,
            ],
        ]
    }

    private func call(
        _ name: String, args: Object, state: Manifest, key: Hybrid.PrivateKey, pin: String
    ) throws -> Data {
        var offset = 0
        if let value = args["offset"] {
            guard let number = value as? Int, number >= 0,
                  CFGetTypeID(value as CFTypeRef) != CFBooleanGetTypeID() else { throw VaultError.invalidID }
            offset = number
        }
        switch name {
        case "private_lists" where Set(args.keys).isSubset(of: ["offset"]):
            return try JSONEncoder().encode(Array(state.lists.keys.sorted().dropFirst(offset).prefix(50)))
        case "private_tasks" where Set(args.keys).isSubset(of: ["listID", "offset"]):
            guard let id = args["listID"] as? String, let list = state.lists[id] else { throw VaultError.notFound }
            let bytes = try list.open(with: key, context: state.context(id, pin: pin))
            let page = try JSONDecoder().decode(TaskPage.self, from: bytes)
            return try JSONEncoder().encode(Array(page.tasks.dropFirst(offset).prefix(50)))
        default:
            throw VaultError.denied
        }
    }
}
