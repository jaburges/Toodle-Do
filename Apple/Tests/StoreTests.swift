import Foundation
import XCTest
@testable import ToodleDo

private final class TestCredentials: StoreCredentials {
    var values: [String: String] = [:]
    var accessTokens: [String: AccessToken] = [:]
    func token(for endpoint: String) -> String? { values[endpoint] }
    func setToken(_ token: String?, for endpoint: String) { values[endpoint] = token }
    func access(for endpoint: String) -> AccessToken? { accessTokens[endpoint] }
    func setAccess(_ access: AccessToken?, for endpoint: String) { accessTokens[endpoint] = access }
}

final class StoreTests: XCTestCase {
    private let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
    private let credentials = TestCredentials()
    private let token = UUID().uuidString
    private let base = "https://sync.example.test"

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private let accessID = "0123456789abcdef0123456789abcdef.access"
    private let accessSecret = String(repeating: "5e", count: 32)

    private func reply(_ request: URLRequest, _ data: Data = Data("[]".utf8), status: Int = 200,
                       headers: [String: String]? = nil) -> (Data, URLResponse) {
        (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }

    @MainActor
    func testOfflineCRUDAndSnapshotPublication() async throws {
        var published: [[Toodle]] = []
        let store = Store(directory: directory, credentials: credentials, publish: { published.append($0) })
        XCTAssertEqual(store.lists, ToodleList.initial)
        XCTAssertEqual(published, [[]])
        XCTAssertTrue(store.save(ToodleList(id: "travel", name: "Travel")))
        XCTAssertTrue(store.save(FieldDefinition(id: "cost", name: "Cost", kind: "number")))
        XCTAssertTrue(store.save(Toodle(listId: "travel", title: "Book", fields: ["cost": "1.2"])))
        let original = try XCTUnwrap(store.tasks.first)
        var task = original
        task.done = true
        XCTAssertTrue(store.save(task))
        XCTAssertFalse(store.save(original))
        XCTAssertFalse(store.delete(try XCTUnwrap(store.lists.last)))
        XCTAssertFalse(store.delete(try XCTUnwrap(store.fields.first)))
        XCTAssertEqual(published.last, store.tasks)
        XCTAssertEqual(published.count, 3)
        await store.sync()
        let reopened = Store(directory: directory, credentials: credentials)
        XCTAssertFalse(reopened.connected)
        XCTAssertEqual(reopened.tasks, store.tasks)
        XCTAssertEqual(reopened.tasks.first?.version, 2)
        XCTAssertEqual(reopened.pendingCount, 4)
        XCTAssertTrue(reopened.delete(try XCTUnwrap(reopened.tasks.first)))
        XCTAssertTrue(reopened.delete(try XCTUnwrap(reopened.fields.first)))
        XCTAssertTrue(reopened.delete(try XCTUnwrap(reopened.lists.last)))
        XCTAssertEqual(reopened.pendingCount, 7)
        XCTAssertTrue(reopened.tasks.isEmpty)
    }

    @MainActor
    func testInvalidChangesAndUnreadableFileDoNotReplaceData() async throws {
        let store = Store(directory: directory, credentials: credentials)
        XCTAssertFalse(store.save(ToodleList.smart[0]))
        XCTAssertFalse(store.save(Toodle(listId: "missing", title: "Invalid")))
        XCTAssertFalse(store.save(Toodle(listId: "work", title: "Invalid", dueAt: .now, dueDate: "2026-11-12")))
        XCTAssertFalse(store.save(Toodle(listId: "work", title: "Invalid", dueDate: "2026-02-31")))
        XCTAssertEqual(store.pendingCount, 0)
        let file = directory.appending(path: "ordinary-v1.json")
        let damaged = Data("truncated".utf8)
        try damaged.write(to: file)
        let reopened = Store(directory: directory, credentials: credentials)
        XCTAssertNotNil(reopened.error)
        XCTAssertFalse(reopened.save(Toodle(listId: "home", title: "Do not commit")))
        XCTAssertEqual(try Data(contentsOf: file), damaged)
    }

    @MainActor
    func testRetryAcrossRestartPreservesOrderKeyRevisionAndExplicitNulls() async throws {
        var sent: [URLRequest] = []
        let transport: SyncClient.Transport = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(self.token)")
            guard request.httpMethod != "GET" else { return self.reply(request) }
            sent.append(request)
            if sent.count == 1 { throw URLError(.networkConnectionLost) }
            if request.httpMethod == "DELETE" { return self.reply(request, Data(), status: 204) }
            let record = Toodle(id: "a", listId: "work", title: "A", version: sent.count - 1)
            return self.reply(request, try Wire.encode(record))
        }
        let store = Store(directory: directory, credentials: credentials, transport: transport)
        XCTAssertTrue(store.save(Toodle(id: "a", listId: "work", title: "A", dueDate: "2026-09-01", timeZone: "UTC")))
        var task = try XCTUnwrap(store.tasks.first)
        task.dueDate = nil
        task.timeZone = nil
        XCTAssertTrue(store.save(task))
        XCTAssertTrue(store.delete(try XCTUnwrap(store.tasks.first)))
        await store.connect(url: base, token: token)
        XCTAssertEqual(store.pendingCount, 3)
        XCTAssertNotNil(store.error)
        let file = try Data(contentsOf: directory.appending(path: "ordinary-v1.json"))
        XCTAssertNil(file.range(of: Data(token.utf8)))
        let reopened = Store(directory: directory, credentials: credentials, transport: transport)
        await reopened.sync()
        XCTAssertNil(reopened.error)
        XCTAssertEqual(reopened.pendingCount, 0)
        XCTAssertEqual(sent.map(\.httpMethod), ["POST", "POST", "PATCH", "DELETE"])
        guard sent.count == 4 else { return }
        let keys = sent.compactMap { $0.value(forHTTPHeaderField: "Idempotency-Key") }
        XCTAssertEqual(keys.count, 4)
        XCTAssertEqual(Set(keys).count, 3)
        XCTAssertEqual(keys.first, keys.dropFirst().first)
        XCTAssertEqual(sent[0].httpBody, sent[1].httpBody)
        XCTAssertEqual(sent[2].value(forHTTPHeaderField: "If-Match"), "1")
        XCTAssertEqual(sent[3].value(forHTTPHeaderField: "If-Match"), "2")
        let patch = try JSONSerialization.jsonObject(with: XCTUnwrap(sent[2].httpBody)) as? [String: NSNull]
        XCTAssertEqual(Set(try XCTUnwrap(patch).keys), ["dueDate", "timeZone"])
    }

    @MainActor
    func testLocalEditsDuringPullAndPushArePreserved() async throws {
        weak var live: Store?
        var inserted = false
        var sent: [String] = []
        let store = Store(directory: directory, credentials: credentials, transport: { request in
            let store = try XCTUnwrap(live)
            if request.httpMethod == "POST" {
                sent.append("POST")
                var task = try XCTUnwrap(store.tasks.first)
                let old = task
                task.title = "New title"
                XCTAssertTrue(store.save(task))
                return self.reply(request, try Wire.encode(old))
            }
            if request.httpMethod == "PATCH" {
                sent.append("PATCH")
                XCTAssertEqual(store.tasks.first?.title, "New title")
                throw URLError(.notConnectedToInternet)
            }
            if request.url?.path == "/v1/tasks", !inserted {
                inserted = true
                XCTAssertTrue(store.save(Toodle(listId: "home", title: "New")))
            }
            return self.reply(request)
        })
        live = store
        await store.connect(url: base, token: token)
        XCTAssertEqual(sent, ["POST", "PATCH"])
        XCTAssertEqual(store.pendingCount, 1)
        XCTAssertEqual(store.tasks.first?.title, "New title")
        XCTAssertEqual(Store(directory: directory, credentials: credentials).tasks, store.tasks)
    }

    @MainActor
    func testConflictSurvivesRelaunchAndRebasesLaterEdits() async throws {
        var remote = ToodleList.initial[0]
        remote.name = "Remote"
        remote.version = 8
        let store = Store(directory: directory, credentials: credentials, transport: { request in
            if request.httpMethod == "PATCH" { return self.reply(request, status: 412) }
            if request.url?.path == "/v1/lists/work" { return self.reply(request, try Wire.encode(remote)) }
            return self.reply(request)
        })
        var list = store.lists[0]
        list.name = "Mine"
        XCTAssertTrue(store.save(list))
        list = store.lists[0]
        list.color = "iris"
        XCTAssertTrue(store.save(list))
        await store.connect(url: base, token: token)
        store.disconnect()
        let reopened = Store(directory: directory, credentials: credentials)
        let conflict = try XCTUnwrap(reopened.conflicts.first)
        XCTAssertTrue(conflict.summary.contains("Remote"))
        reopened.resolve(conflict, keepMine: true)
        XCTAssertEqual(reopened.pendingCount, 2)
        let rebased = try XCTUnwrap(reopened.lists.first { $0.id == "work" })
        XCTAssertEqual(rebased.version, 10)
        XCTAssertEqual(rebased.color, "iris")
        XCTAssertEqual(rebased.name, "Mine")
        XCTAssertTrue(reopened.conflicts.isEmpty)
    }

    @MainActor
    func testServerChoicePreservesOtherRecordsAndDisconnectBlocksReplay() async throws {
        var remote = ToodleList.initial[0]
        remote.name = "Remote"
        remote.version = 2
        let store = Store(directory: directory, credentials: credentials, transport: { request in
            XCTAssertEqual(request.url?.host, "sync.example.test")
            if request.httpMethod == "DELETE" { return self.reply(request, status: 409) }
            if request.url?.path == "/v1/lists/work" { return self.reply(request, try Wire.encode(remote)) }
            return self.reply(request)
        })
        XCTAssertTrue(store.delete(store.lists[0]))
        XCTAssertTrue(store.save(Toodle(listId: "home", title: "Unrelated")))
        await store.connect(url: base, token: token)
        store.disconnect()
        XCTAssertTrue(credentials.values.isEmpty)
        store.resolve(try XCTUnwrap(store.conflicts.first), keepMine: false)
        XCTAssertTrue(store.lists.contains(remote))
        XCTAssertEqual(store.pendingCount, 1)
        await store.connect(url: "https://different.example.test", token: token)
        XCTAssertFalse(store.connected)
        XCTAssertEqual(store.serverURL, base)
        XCTAssertEqual(store.tasks.first?.title, "Unrelated")
        XCTAssertNotNil(store.error)
    }

    @MainActor
    func testDisconnectDuringWriteIgnoresOldAcknowledgement() async throws {
        weak var live: Store?
        let store = Store(directory: directory, credentials: credentials, transport: { request in
            if request.httpMethod == "POST" {
                let store = try XCTUnwrap(live)
                store.disconnect()
                return self.reply(request, try Wire.encode(XCTUnwrap(store.tasks.first)))
            }
            return self.reply(request)
        })
        live = store
        XCTAssertTrue(store.save(Toodle(listId: "work", title: "Pending")))
        await store.connect(url: base, token: token)
        XCTAssertFalse(store.connected)
        XCTAssertFalse(store.syncing)
        XCTAssertEqual(store.pendingCount, 1)
        // Even a previously saved credential left behind by Keychain should not
        // silently undo an explicit disconnect on next launch.
        credentials.values[base] = token
        let reopened = Store(directory: directory, credentials: credentials)
        XCTAssertFalse(reopened.connected)
        XCTAssertEqual(reopened.pendingCount, 1)
    }

    @MainActor
    func testFailedFirstAuthenticationDoesNotBindOfflineChanges() async throws {
        let store = Store(directory: directory, credentials: credentials, transport: { request in
            XCTAssertEqual(request.httpMethod, "GET")
            return self.reply(request, status: 401)
        })
        XCTAssertTrue(store.save(Toodle(listId: "personal", title: "Private to this device")))
        await store.connect(url: base, token: token)
        XCTAssertNotNil(store.error)
        XCTAssertEqual(store.serverURL, "")
        XCTAssertTrue(credentials.values.isEmpty)
        XCTAssertEqual(store.pendingCount, 1)
        XCTAssertFalse(store.connected)
    }

    @MainActor
    func testRecreateMissingListKeepsQueuedTasksAndRewritesReferences() async throws {
        let store = Store(directory: directory, credentials: credentials, transport: { request in
            if request.url?.path == "/v1/lists/work" { return self.reply(request, status: 404) }
            return self.reply(request)
        })
        var list = store.lists[0]
        list.name = "Recovered"
        XCTAssertTrue(store.save(list))
        XCTAssertTrue(store.save(Toodle(listId: list.id, title: "Keep")))
        await store.connect(url: base, token: token)
        store.disconnect()
        store.resolve(try XCTUnwrap(store.conflicts.first), keepMine: true)
        let newID = try XCTUnwrap(store.lists.first { $0.name == "Recovered" }?.id)
        XCTAssertNotEqual(newID, list.id)
        XCTAssertEqual(store.tasks.first?.listId, newID)
        XCTAssertEqual(store.pendingCount, 2)
        let data = try Data(contentsOf: directory.appending(path: "ordinary-v1.json"))
        let pending = try Wire.decode(OfflineState.self, data).pending
        XCTAssertEqual(pending.map(\.method), ["POST", "POST"])
        let posted = try JSONSerialization.jsonObject(with: XCTUnwrap(pending.last?.body())) as? [String: Any]
        XCTAssertEqual(posted?["listId"] as? String, newID)
    }

    @MainActor
    func testSafeEndpointAndRequestPaths() async throws {
        var requests = 0
        let transport: SyncClient.Transport = { request in
            requests += 1
            return self.reply(request, status: 302)
        }
        for url in ["http://example.test", "http://localhost.example.test", "https://user@host", "https://host/v1",
                    "https://host?query", "https://host#fragment", "https://host/../unsafe"] {
            XCTAssertThrowsError(try SyncClient(url: url, token: token, transport: transport))
        }
        for url in ["http://localhost:8765", "http://127.0.0.1", "http://[::1]:8765", base] {
            XCTAssertNoThrow(try SyncClient(url: url, token: token, transport: transport))
        }
        let client = try SyncClient(url: base, token: token, transport: transport)
        for path in ["//host/v1/agents", "/v1/../other", "/v1/%2e%2e/other", "/v1/agents"] {
            do {
                _ = try await client.request("GET", path)
                XCTFail("Expected a refusal")
            } catch { XCTAssertTrue(error is StoreError) }
        }
        XCTAssertEqual(requests, 1)
    }

    @MainActor
    func testAccessHeadersAccompanyEveryRequestAndPersistInKeychain() async throws {
        var seen: [URLRequest] = []
        let transport: SyncClient.Transport = { request in
            seen.append(request)
            if request.httpMethod == "POST" {
                let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any]
                let record = Toodle(id: body?["id"] as? String ?? "", listId: "work", title: "Synced", version: 1)
                return self.reply(request, try Wire.encode(record))
            }
            return self.reply(request)
        }
        let store = Store(directory: directory, credentials: credentials, transport: transport)
        XCTAssertTrue(store.save(Toodle(listId: "work", title: "Synced")))
        await store.connect(url: base, token: token, accessID: " \(accessID) ", accessSecret: accessSecret)
        XCTAssertNil(store.error)
        XCTAssertTrue(store.usesAccess)
        XCTAssertEqual(credentials.accessTokens[base], AccessToken(clientID: accessID, clientSecret: accessSecret))
        XCTAssertEqual(Set(seen.map { $0.httpMethod ?? "" }), ["GET", "POST"])
        for request in seen {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(token)")
            XCTAssertEqual(request.value(forHTTPHeaderField: "CF-Access-Client-Id"), accessID)
            XCTAssertEqual(request.value(forHTTPHeaderField: "CF-Access-Client-Secret"), accessSecret)
        }
        let file = try Data(contentsOf: directory.appending(path: "ordinary-v1.json"))
        XCTAssertNil(file.range(of: Data(accessSecret.utf8)))

        seen.removeAll()
        let reopened = Store(directory: directory, credentials: credentials, transport: transport)
        XCTAssertTrue(reopened.usesAccess)
        await reopened.sync()
        XCTAssertFalse(seen.isEmpty)
        XCTAssertTrue(seen.allSatisfy { $0.value(forHTTPHeaderField: "CF-Access-Client-Secret") == accessSecret })

        seen.removeAll()
        await reopened.updateAccess(id: "", secret: "")
        XCTAssertFalse(reopened.usesAccess)
        XCTAssertNil(credentials.accessTokens[base])
        XCTAssertFalse(seen.isEmpty)
        XCTAssertTrue(seen.allSatisfy { $0.value(forHTTPHeaderField: "CF-Access-Client-Id") == nil })

        await reopened.updateAccess(id: accessID, secret: accessSecret)
        XCTAssertTrue(reopened.usesAccess)
        reopened.disconnect()
        XCTAssertTrue(credentials.values.isEmpty)
        XCTAssertTrue(credentials.accessTokens.isEmpty)
    }

    @MainActor
    func testBlankAccessFieldsSendNoHeadersAndHalfTokensAreRejected() async throws {
        var seen: [URLRequest] = []
        let store = Store(directory: directory, credentials: credentials, transport: { request in
            seen.append(request)
            return self.reply(request)
        })
        await store.connect(url: base, token: token, accessID: accessID, accessSecret: " ")
        XCTAssertTrue(store.error?.contains("both") == true)
        XCTAssertTrue(seen.isEmpty)
        XCTAssertFalse(store.connected)
        await store.connect(url: base, token: token, accessID: "", accessSecret: "")
        XCTAssertTrue(store.connected)
        XCTAssertFalse(store.usesAccess)
        XCTAssertFalse(seen.isEmpty)
        XCTAssertTrue(seen.allSatisfy {
            $0.value(forHTTPHeaderField: "CF-Access-Client-Id") == nil
                && $0.value(forHTTPHeaderField: "CF-Access-Client-Secret") == nil
        })
        XCTAssertTrue(credentials.accessTokens.isEmpty)
    }

    @MainActor
    func testCloudflareAccessBlocksExplainTheServiceToken() async throws {
        let html = Data("<!DOCTYPE html><title>Sign in ・ Cloudflare Access</title>".utf8)
        let responses: [(Int, [String: String], Data)] = [
            (302, ["Location": "https://team.cloudflareaccess.com/cdn-cgi/access/login/todo.example.com"], Data()),
            (403, ["Content-Type": "text/html", "CF-Ray": "8f00000000000000-SEA"], Data("Forbidden".utf8)),
            (401, ["Content-Type": "text/html", "Server": "cloudflare"], Data()),
            (200, ["Content-Type": "text/html; charset=utf-8"],
             Data("<a href=\"https://team.cloudflareaccess.com/cdn-cgi/access/login\">Sign in</a>".utf8)),
            (403, ["Content-Type": "text/html"], html),
        ]
        for (status, headers, body) in responses {
            let transport: SyncClient.Transport = { request in self.reply(request, body, status: status, headers: headers) }
            for access in [nil, AccessToken(clientID: accessID, clientSecret: accessSecret)] {
                let client = try SyncClient(url: base, token: token, access: access, transport: transport)
                do {
                    _ = try await client.request("GET", "/v1/agents")
                    XCTFail("Expected an Access failure for \(status)")
                } catch let failure as AccessFailure {
                    XCTAssertEqual(failure.configured, access != nil)
                    XCTAssertTrue(failure.localizedDescription.contains("Cloudflare Access rejected the request"))
                    XCTAssertTrue(failure.localizedDescription.contains("Settings"))
                }
            }
        }

        let store = Store(directory: directory, credentials: credentials, transport: { request in
            self.reply(request, status: 302, headers: ["Location": "https://team.cloudflareaccess.com/cdn-cgi/access/login"])
        })
        await store.connect(url: base, token: token)
        XCTAssertTrue(store.error?.contains("Cloudflare Access rejected the request") == true)
        XCTAssertFalse(store.connected)
    }

    @MainActor
    func testServerErrorsAndOtherRedirectsAreNotMistakenForAccess() async throws {
        let cases: [(Int, [String: String], Data)] = [
            (403, ["Content-Type": "application/json", "CF-Ray": "8f00000000000000-SEA"],
             Data(#"{"detail":"agent tokens cannot use owner routes"}"#.utf8)),
            (401, ["Content-Type": "application/json"], Data(#"{"detail":"invalid token"}"#.utf8)),
            (302, ["Location": "https://other.example.test/"], Data()),
        ]
        for (status, headers, body) in cases {
            let client = try SyncClient(url: base, token: token, transport: { request in
                self.reply(request, body, status: status, headers: headers)
            })
            do {
                _ = try await client.request("GET", "/v1/agents")
                XCTFail("Expected a failure for \(status)")
            } catch {
                XCTAssertFalse(error is AccessFailure, "\(status) misread as Access")
            }
        }
    }
}
