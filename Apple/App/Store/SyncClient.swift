import Foundation
import Security

protocol StoreCredentials {
    func token(for endpoint: String) throws -> String?
    func setToken(_ token: String?, for endpoint: String) throws
    func access(for endpoint: String) throws -> AccessToken?
    func setAccess(_ access: AccessToken?, for endpoint: String) throws
}

struct KeychainCredentials: StoreCredentials {
    private static let tokenService = "com.burgess.toodledo.sync"
    private static let accessService = "com.burgess.toodledo.access"

    private func query(_ service: String, _ endpoint: String, protected: Bool) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: endpoint,
            kSecUseDataProtectionKeychain as String: protected
        ]
    }

    // Ad hoc signed Mac downloads have no team entitlement for the data
    // protection keychain, so they fall back to the login keychain.
    private func keychain(_ operation: (Bool) -> OSStatus) -> OSStatus {
        let status = operation(true)
        #if os(macOS)
        if status == errSecMissingEntitlement { return operation(false) }
        #endif
        return status
    }

    private func read(_ service: String, _ endpoint: String, _ label: String) throws -> Data? {
        var result: CFTypeRef?
        let status = keychain { protected in
            var search = query(service, endpoint, protected: protected)
            search[kSecReturnData as String] = true
            result = nil
            return SecItemCopyMatching(search as CFDictionary, &result)
        }
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw StoreError("Cannot read the \(label) from Keychain (\(status)).")
        }
        return data
    }

    private func write(_ data: Data?, _ service: String, _ endpoint: String, _ label: String) throws {
        guard let data else {
            let status = keychain { SecItemDelete(query(service, endpoint, protected: $0) as CFDictionary) }
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw StoreError("Cannot remove the \(label) from Keychain (\(status)).")
            }
            return
        }
        let status = keychain { protected in
            let search = query(service, endpoint, protected: protected)
            var attributes: [String: Any] = [kSecValueData as String: data]
            if protected {
                attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            }
            var status = SecItemUpdate(search as CFDictionary, attributes as CFDictionary)
            if status == errSecItemNotFound {
                status = SecItemAdd(search.merging(attributes) { _, value in value } as CFDictionary, nil)
            }
            return status
        }
        guard status == errSecSuccess else {
            throw StoreError("Cannot save the \(label) in Keychain (\(status)).")
        }
    }

    func token(for endpoint: String) throws -> String? {
        guard let data = try read(Self.tokenService, endpoint, "sync token") else { return nil }
        guard let token = String(data: data, encoding: .utf8) else {
            throw StoreError("Cannot read the sync token from Keychain.")
        }
        return token
    }

    func setToken(_ token: String?, for endpoint: String) throws {
        try write(token.map { Data($0.utf8) }, Self.tokenService, endpoint, "sync token")
    }

    func access(for endpoint: String) throws -> AccessToken? {
        guard let data = try read(Self.accessService, endpoint, "Access service token") else { return nil }
        return try JSONDecoder().decode(AccessToken.self, from: data)
    }

    func setAccess(_ access: AccessToken?, for endpoint: String) throws {
        try write(access.map { try JSONEncoder().encode($0) }, Self.accessService, endpoint, "Access service token")
    }
}

/// A Cloudflare Access service token, sent with every request when the server sits behind Access.
struct AccessToken: Codable, Equatable {
    let clientID: String
    let clientSecret: String

    /// Returns nil when both fields are blank, for servers that are not behind Cloudflare Access.
    static func parse(id: String, secret: String) throws -> AccessToken? {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        if id.isEmpty && secret.isEmpty { return nil }
        guard !id.isEmpty, !secret.isEmpty else {
            throw StoreError("Enter both the Access Client ID and Access Client Secret, or leave both blank.")
        }
        guard [id, secret].allSatisfy({ $0.utf8.count <= 512 && $0.utf8.allSatisfy { (33...126).contains($0) } }) else {
            throw StoreError("Enter a valid Cloudflare Access service token (visible ASCII characters, no spaces).")
        }
        return AccessToken(clientID: id, clientSecret: secret)
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct HTTPFailure: LocalizedError {
    let status: Int
    let detail: String
    var errorDescription: String? { "Sync server (\(status)): \(detail)" }
}

struct AccessFailure: LocalizedError {
    let configured: Bool
    var errorDescription: String? {
        let message = "Cloudflare Access rejected the request. Check the Access service token in Settings → Sync server."
        return configured ? message : message + " This server requires an Access Client ID and Client Secret."
    }
}

struct SyncClient {
    typealias Transport = @MainActor (URLRequest) async throws -> (Data, URLResponse)

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    static func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }

    /// Toodle-Do always answers in JSON. Cloudflare Access answers a missing or wrong
    /// service token with a redirect to its login page or an HTML 401/403.
    static func accessBlocked(_ response: HTTPURLResponse, _ body: Data) -> Bool {
        if let location = response.value(forHTTPHeaderField: "Location"),
           let host = URL(string: location, relativeTo: response.url)?.host?.lowercased(),
           host == "cloudflareaccess.com" || host.hasSuffix(".cloudflareaccess.com") {
            return true
        }
        let type = response.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        guard !type.contains("json") else { return false }
        let text = String(decoding: body.prefix(65_536), as: UTF8.self).lowercased()
        if text.contains("cloudflareaccess.com") { return true }
        let cloudflare = response.value(forHTTPHeaderField: "CF-Ray") != nil
            || response.value(forHTTPHeaderField: "Server")?.lowercased().contains("cloudflare") == true
            || text.contains("cloudflare")
        return [401, 403].contains(response.statusCode) && cloudflare
    }

    let endpoint: String
    private let token: String
    private var access: AccessToken?
    private let transport: Transport

    var usesAccess: Bool { access != nil }

    init(url: String, token: String, access: AccessToken? = nil, transport: @escaping Transport) throws {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let invalid = StoreError("Enter an HTTPS server URL without credentials, query or /v1. HTTP is only allowed on loopback.")
        guard var parts = URLComponents(string: trimmed, encodingInvalidCharacters: false),
              let scheme = parts.scheme?.lowercased(), let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              !trimmed.contains("%"), !trimmed.contains("\\"),
              (1...65535).contains(parts.port ?? 1),
              scheme == "https" || (scheme == "http" && ["localhost", "127.0.0.1", "[::1]"].contains(host))
        else { throw invalid }
        parts.scheme = scheme
        parts.host = host
        if (scheme == "https" && parts.port == 443) || (scheme == "http" && parts.port == 80) { parts.port = nil }
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        guard !parts.path.hasSuffix("/v1"), !parts.path.contains("//"),
              parts.path.split(separator: "/").allSatisfy({ $0 != "." && $0 != ".." }),
              let endpoint = parts.url?.absoluteString else { throw invalid }
        guard token.utf8.count >= 32, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw StoreError("Enter a valid owner token (at least 32 visible ASCII characters).")
        }
        self.endpoint = endpoint
        self.token = token
        self.access = access
        self.transport = transport
    }

    func with(access: AccessToken?) -> SyncClient {
        var copy = self
        copy.access = access
        return copy
    }

    @MainActor
    func request(_ method: String, _ path: String, body: Data? = nil, version: Int? = nil,
                 key: UUID? = nil) async throws -> Data {
        guard ["GET", "POST", "PATCH", "DELETE"].contains(method),
              path.starts(with: "/v1/"), !path.contains("//"),
              let components = URLComponents(string: path, encodingInvalidCharacters: false),
              components.fragment == nil,
              components.percentEncodedPath.split(separator: "/").allSatisfy({ Wire.validID(String($0)) }),
              let url = URL(string: endpoint + path, encodingInvalidCharacters: false) else {
            throw StoreError("Invalid API path or method.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let access {
            request.setValue(access.clientID, forHTTPHeaderField: "CF-Access-Client-Id")
            request.setValue(access.clientSecret, forHTTPHeaderField: "CF-Access-Client-Secret")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let version { request.setValue(String(version), forHTTPHeaderField: "If-Match") }
        if method != "GET" { request.setValue((key ?? UUID()).uuidString, forHTTPHeaderField: "Idempotency-Key") }

        let (data, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse, http.url == url else { throw StoreError("Unexpected sync response.") }
        if Self.accessBlocked(http, data) { throw AccessFailure(configured: access != nil) }
        if (300...399).contains(http.statusCode) { throw StoreError("Redirect refused. Enter the final server URL.") }
        guard (200...299).contains(http.statusCode) else {
            struct Message: Decodable { let detail: String }
            let detail = (try? JSONDecoder().decode(Message.self, from: data))?.detail
            throw HTTPFailure(status: http.statusCode, detail: detail ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }
        return data
    }
}
