import Foundation
import Security

/// Implementations must protect secrets, and reject inserts over an existing item.
public protocol VaultKeyStore: Sendable {
    func insert(_ data: Data, account: String) throws
    func load(account: String) throws -> Data
    func delete(account: String) throws
}

public struct KeychainVaultStore: VaultKeyStore {
    private let service: String
    private let useDataProtection: Bool

    public init(service: String = "ToodleVault.devices.v1") {
        self.service = service
        self.useDataProtection = true
    }

    #if os(macOS)
    // A standalone CLI does not normally have app Keychain entitlements.
    package init(bridgeService: String) {
        self.service = bridgeService
        self.useDataProtection = false
    }
    #endif

    private func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
            kSecUseDataProtectionKeychain as String: useDataProtection,
        ]
    }

    public func insert(_ data: Data, account: String) throws {
        var attributes = query(account)
        if useDataProtection {
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }
        attributes[kSecValueData as String] = data
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
    }

    public func load(account: String) throws -> Data {
        var attributes = query(account)
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            throw VaultError.keychain(status)
        }
        return data
    }

    public func delete(account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw VaultError.keychain(status)
        }
    }
}
