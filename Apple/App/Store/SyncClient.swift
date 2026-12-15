import Foundation
import Security

protocol StoreCredentials {
    func token(for endpoint: String) throws -> String?
    func setToken(_ token: String?, for endpoint: String) throws
}

struct KeychainCredentials: StoreCredentials {
    private func query(_ endpoint: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.burgess.toodledo.sync",
            kSecAttrAccount as String: endpoint,
            kSecUseDataProtectionKeychain as String: true
        ]
    }

    func token(for endpoint: String) throws -> String? {
        var search = query(endpoint)
        search[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, let token = String(data: data, encoding: .utf8) else {
            throw StoreError("Cannot read the sync token from Keychain (\(status)).")
        }
        return token
    }

    func setToken(_ token: String?, for endpoint: String) throws {
        var search = query(endpoint)
        guard let token else {
            let status = SecItemDelete(search as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw StoreError("Cannot remove the sync token from Keychain (\(status)).")
            }
            return
        }
        let attributes: [String: Any] = [
            kSecValueData as String: Data(token.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(search as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            search.merge(attributes) { _, value in value }
            status = SecItemAdd(search as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw StoreError("Cannot save the sync token in Keychain (\(status)).")
        }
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

    let endpoint: String
    private let token: String
    private let transport: Transport

    init(url: String, token: String, transport: @escaping Transport) throws {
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
        self.transport = transport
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
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let version { request.setValue(String(version), forHTTPHeaderField: "If-Match") }
        if method != "GET" { request.setValue((key ?? UUID()).uuidString, forHTTPHeaderField: "Idempotency-Key") }

        let (data, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse, http.url == url else { throw StoreError("Unexpected sync response.") }
        if (300...399).contains(http.statusCode) { throw StoreError("Redirect refused. Enter the final server URL.") }
        guard (200...299).contains(http.statusCode) else {
            struct Message: Decodable { let detail: String }
            let detail = (try? JSONDecoder().decode(Message.self, from: data))?.detail
            throw HTTPFailure(status: http.statusCode, detail: detail ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }
        return data
    }
}
