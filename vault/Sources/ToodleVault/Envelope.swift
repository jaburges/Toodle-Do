import CryptoKit
import Darwin
import Foundation

public enum VaultError: Error, Equatable {
    case invalidVault, invalidID, alreadyExists, notFound, denied, conflict, unavailable
    case keychain(Int32)
}

typealias Hybrid = XWingMLKEM768X25519
typealias Signing = Curve25519.Signing

func fingerprint(_ bytes: Data) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}

func validateID(_ id: String) throws {
    guard (1...100).contains(id.utf8.count),
          id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
              || (97...122).contains($0) || $0 == 45 || $0 == 95 })
    else { throw VaultError.invalidID }
}

struct Wrap: Codable {
    let encapsulation: Data
    let ciphertext: Data

    init(_ bytes: Data, to recipient: Data, info: String) throws {
        var sender = try HPKE.Sender(
            recipientKey: Hybrid.PublicKey(rawRepresentation: recipient),
            ciphersuite: .XWingMLKEM768X25519_SHA256_AES_GCM_256,
            info: Data(info.utf8)
        )
        encapsulation = sender.encapsulatedKey
        ciphertext = try sender.seal(bytes)
    }

    func open(with key: Hybrid.PrivateKey, info: String) throws -> Data {
        var recipient = try HPKE.Recipient(
            privateKey: key, ciphersuite: .XWingMLKEM768X25519_SHA256_AES_GCM_256,
            info: Data(info.utf8), encapsulatedKey: encapsulation
        )
        return try recipient.open(ciphertext)
    }
}

struct Owner: Codable {
    let publicKey: Data
    let signingKey: Wrap

    init(publicKey: Data, signer: Signing.PrivateKey) throws {
        self.publicKey = publicKey
        signingKey = try Wrap(
            signer.rawRepresentation, to: publicKey,
            info: "ToodleVault/1/owner/\(fingerprint(signer.publicKey.rawRepresentation))/\(fingerprint(publicKey))"
        )
    }
}

struct SealedList: Codable {
    let ciphertext: Data
    let wraps: [String: Wrap]

    init(_ bytes: Data, context: String, recipients: [Data]) throws {
        let key = SymmetricKey(size: .bits256)
        let box = try AES.GCM.seal(bytes, using: key, authenticating: Data(context.utf8))
        guard let combined = box.combined else { throw VaultError.invalidVault }
        ciphertext = combined
        var wrapped = [String: Wrap]()
        for recipient in recipients {
            let id = fingerprint(recipient)
            guard wrapped[id] == nil else { throw VaultError.invalidVault }
            wrapped[id] = try key.withUnsafeBytes {
                try Wrap(Data($0), to: recipient, info: "\(context)/key/\(id)")
            }
        }
        wraps = wrapped
    }

    func open(with key: Hybrid.PrivateKey, context: String) throws -> Data {
        let id = fingerprint(key.publicKey.rawRepresentation)
        guard let wrap = wraps[id] else { throw VaultError.denied }
        let bytes = try wrap.open(with: key, info: "\(context)/key/\(id)")
        guard bytes.count == 32 else { throw VaultError.invalidVault }
        return try AES.GCM.open(
            AES.GCM.SealedBox(combined: ciphertext), using: SymmetricKey(data: bytes),
            authenticating: Data(context.utf8)
        )
    }
}

struct Manifest: Codable {
    let version: Int
    var revision: UInt64
    let recovery: Owner
    var devices: [String: Owner]
    var agents: [String: AgentGrant]
    var lists: [String: SealedList]

    func signer(for key: Hybrid.PrivateKey, pin: String) throws -> Signing.PrivateKey {
        let id = fingerprint(key.publicKey.rawRepresentation)
        let owner = id == fingerprint(recovery.publicKey) ? recovery : devices[id]
        guard let owner else { throw VaultError.denied }
        let bytes = try owner.signingKey.open(with: key, info: "ToodleVault/1/owner/\(pin)/\(id)")
        let signer = try Signing.PrivateKey(rawRepresentation: bytes)
        guard fingerprint(signer.publicKey.rawRepresentation) == pin else { throw VaultError.invalidVault }
        return signer
    }

    func context(_ listID: String, pin: String) -> String {
        "ToodleVault/1/list/\(pin)/\(listID)"
    }

    mutating func seal(_ bytes: Data, listID: String, pin: String) throws {
        let recipients = [recovery.publicKey] + devices.values.map(\.publicKey)
            + agents.values.filter(\.enabled).map(\.publicKey)
        lists[listID] = try SealedList(bytes, context: context(listID, pin: pin), recipients: recipients)
    }

    mutating func rotateAll(with key: Hybrid.PrivateKey, pin: String) throws {
        for id in Array(lists.keys) {
            guard let list = lists[id] else { throw VaultError.invalidVault }
            let bytes = try list.open(with: key, context: context(id, pin: pin))
            try seal(bytes, listID: id, pin: pin)
        }
    }
}

/// Sign exact bytes, not a reserialization. X-Wing base mode alone does not authenticate the sender.
struct SignedFile: Codable {
    let verifier: Data
    let body: Data
    let signature: Data
    var pin: String { fingerprint(verifier) }

    init(_ manifest: Manifest, signer: Signing.PrivateKey) throws {
        verifier = signer.publicKey.rawRepresentation
        body = try JSONEncoder().encode(manifest)
        signature = try signer.signature(for: body)
    }

    static func read(_ url: URL) throws -> SignedFile {
        try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    func verified(pin expected: String) throws -> Manifest {
        guard pin == expected, try Signing.PublicKey(rawRepresentation: verifier)
            .isValidSignature(signature, for: body) else { throw VaultError.invalidVault }
        let state = try JSONDecoder().decode(Manifest.self, from: body)
        guard state.version == 1 else { throw VaultError.invalidVault }
        return state
    }

    func write(to url: URL) throws {
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtection)
        #endif
        try JSONEncoder().encode(self).write(to: url, options: options)
    }
}

/// All cooperating readers/writers use the stable sidecar: the snapshot itself is atomically replaced.
func locked<T>(_ url: URL, exclusive: Bool = false, _ action: () throws -> T) throws -> T {
    guard url.isFileURL else { throw VaultError.unavailable }
    let fd = Darwin.open(url.path + ".lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw VaultError.unavailable }
    defer { Darwin.close(fd) }
    guard flock(fd, exclusive ? LOCK_EX : LOCK_SH) == 0 else { throw VaultError.unavailable }
    return try action()
}
