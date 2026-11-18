import Testing
import Foundation
@testable import SyncFeature
import AmgiAppCore
import AnkiKit
import AnkiSync

// MARK: - URLProtocol stub

/// Stands in for the network: every request through the stubbed
/// `URLSession` is answered from `handler` and recorded in `seen`, so
/// no test ever opens a real connection.
private final class StubURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest, Data) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    /// URLSession moves `httpBody` onto `httpBodyStream` before the
    /// protocol sees the request, so the body is read from either.
    static func body(of request: URLRequest) -> Data {
        if let httpBody = request.httpBody { return httpBody }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request, Self.body(of: request))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class Box<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

/// A session whose only protocol class is the stub; `handler` maps a
/// request (and its body) to a status code and a JSON body, and every
/// request is appended to `seen`.
private func stubSession(
    seen: Box<[URLRequest]> = Box([]),
    _ handler: @escaping @Sendable (URLRequest, Data) throws -> (Int, String)
) -> URLSession {
    StubURLProtocol.handler = { request, body in
        seen.value.append(request)
        let (status, responseBody) = try handler(request, body)
        guard let url = request.url else { throw URLError(.badURL) }
        let response = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (response, Data(responseBody.utf8))
    }
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubURLProtocol.self]
    return URLSession(configuration: config)
}

// MARK: - Tests

/// Discovery, token exchange, and account deletion against a stubbed
/// `URLProtocol` — no real network. Serialized: the stub's handler is a
/// single global.
@Suite(.serialized) struct CloudAccountAPITests {

    @Test func discoveryParsesWellKnownDocument() async throws {
        let seen = Box<[URLRequest]>([])
        let session = stubSession(seen: seen) { _, _ in
            (200, """
            {
              "name": "Ijuka Cloud",
              "sync_url": "https://sync.example.com",
              "login_url": "https://cloud.example.com/login",
              "delete_account_url": "https://cloud.example.com/api/account"
            }
            """)
        }
        // No scheme: normalized to https like the custom-server field.
        let api = CloudAccountAPI(serverBaseURL: "cloud.example.com", session: session)
        let discovery = try await api.discover()
        #expect(discovery == CloudServerDiscovery(
            name: "Ijuka Cloud",
            syncURL: "https://sync.example.com",
            loginURL: "https://cloud.example.com/login",
            deleteAccountURL: "https://cloud.example.com/api/account"
        ))
        #expect(seen.value.count == 1)
        #expect(seen.value[0].url?.absoluteString == "https://cloud.example.com/.well-known/ijuka-cloud")
        #expect(seen.value[0].httpMethod == "GET")
    }

    @Test func discoveryRejectsMalformedJSON() async throws {
        let session = stubSession { _, _ in (200, "not json") }
        let api = CloudAccountAPI(serverBaseURL: "https://cloud.example.com", session: session)
        await #expect(throws: CloudAccountAPIError.malformedResponse(path: "/.well-known/ijuka-cloud")) {
            try await api.discover()
        }
    }

    @Test func discoveryRejectsHTTPError() async throws {
        let session = stubSession { _, _ in (404, "{}") }
        let api = CloudAccountAPI(serverBaseURL: "https://cloud.example.com", session: session)
        await #expect(throws: CloudAccountAPIError.httpError(status: 404, path: "/.well-known/ijuka-cloud")) {
            try await api.discover()
        }
    }

    @Test func insecureServerAddressIsRejected() async throws {
        let session = stubSession { _, _ in (200, "{}") }
        let api = CloudAccountAPI(serverBaseURL: "http://insecure.example.com", session: session)
        await #expect(throws: CloudAccountAPIError.invalidServerAddress("http://insecure.example.com")) {
            try await api.discover()
        }
    }

    @Test func tokenExchangeSuccess() async throws {
        let seen = Box<[URLRequest]>([])
        let seenBodies = Box<[Data]>([])
        let session = stubSession(seen: seen) { request, body in
            seenBodies.value.append(body)
            return (200, """
            {
              "sync_url": "https://sync.example.com",
              "sync_key": "sk-1",
              "account_id": "acc-1",
              "email": "a@b.example",
              "session_token": "tok-1"
            }
            """)
        }
        let api = CloudAccountAPI(serverBaseURL: "https://cloud.example.com", session: session)
        let token = try await api.exchangeCode("abc123")
        #expect(token == CloudToken(
            syncURL: "https://sync.example.com",
            syncKey: "sk-1",
            accountID: "acc-1",
            email: "a@b.example",
            sessionToken: "tok-1"
        ))
        #expect(seen.value.count == 1)
        let request = seen.value[0]
        #expect(request.url?.path == "/api/app/token")
        #expect(request.httpMethod == "POST")
        let bodyText = String(data: seenBodies.value.first ?? Data(), encoding: .utf8) ?? ""
        #expect(bodyText.contains("\"code\":\"abc123\""))
    }

    @Test func tokenExchangeHTTPError() async throws {
        let session = stubSession { _, _ in (401, "{}") }
        let api = CloudAccountAPI(serverBaseURL: "https://cloud.example.com", session: session)
        await #expect(throws: CloudAccountAPIError.httpError(status: 401, path: "/api/app/token")) {
            try await api.exchangeCode("bad-code")
        }
    }

    @Test func tokenExchangeMalformedBody() async throws {
        let session = stubSession { _, _ in (200, "<html>login</html>") }
        let api = CloudAccountAPI(serverBaseURL: "https://cloud.example.com", session: session)
        await #expect(throws: CloudAccountAPIError.malformedResponse(path: "/api/app/token")) {
            try await api.exchangeCode("abc123")
        }
    }

    @Test func deleteAccountSuccess() async throws {
        let seen = Box<[URLRequest]>([])
        let session = stubSession(seen: seen) { _, _ in (204, "") }
        let api = CloudAccountAPI(serverBaseURL: "https://cloud.example.com", session: session)
        try await api.deleteAccount(sessionToken: "tok-1")
        #expect(seen.value.count == 1)
        let request = seen.value[0]
        #expect(request.httpMethod == "DELETE")
        #expect(request.url?.path == "/api/account")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok-1")
    }

    @Test func deleteAccountFailureThrows() async throws {
        let session = stubSession { _, _ in (500, "") }
        let api = CloudAccountAPI(serverBaseURL: "https://cloud.example.com", session: session)
        await #expect(throws: CloudAccountAPIError.httpError(status: 500, path: "/api/account")) {
            try await api.deleteAccount(sessionToken: "tok-1")
        }
    }

    @Test func deleteAccountPrefersDiscoveryURL() async throws {
        let seen = Box<[URLRequest]>([])
        let session = stubSession(seen: seen) { _, _ in (200, "") }
        let api = CloudAccountAPI(serverBaseURL: "https://cloud.example.com", session: session)
        try await api.deleteAccount(
            sessionToken: "tok-1",
            deleteURL: "https://accounts.example.com/api/account"
        )
        #expect(seen.value[0].url?.absoluteString == "https://accounts.example.com/api/account")
    }

    @Test func callbackCodeParsing() {
        #expect(CloudCallback.code(from: URL(string: "ijuka-cloud://auth?code=xyz")!) == "xyz")
        #expect(CloudCallback.code(from: URL(string: "ijuka-cloud://auth?code=")!) == "")
        #expect(CloudCallback.code(from: URL(string: "ijuka-cloud://auth")!) == nil)
        #expect(CloudCallback.code(from: URL(string: "ijuka-cloud://other?code=xyz")!) == nil)
        #expect(CloudCallback.code(from: URL(string: "https://cloud.example.com/auth?code=xyz")!) == nil)
    }
}

/// A completed cloud sign-in is stored through the existing
/// custom-server path (Keychain endpoint/host key/username + syncMode
/// `.custom`), plus the cloud session token and account record.
///
/// The keychain items are scoped by the `ProfileScope` anchor, which
/// other suites in this target also mutate, so each test pins a unique
/// anchor first: the scoped keys are then namespaced to this suite and
/// no concurrent test can read or overwrite them.
@Suite(.serialized) struct CloudAccountStorageTests {

    /// A profile anchor no other suite uses, so the per-profile
    /// keychain and UserDefaults keys this suite writes are its own.
    private static let testAnchor = "p5-cloud-account-test"

    private func withPinnedProfile<T>(_ body: () throws -> T) rethrows -> T {
        let saved = UserDefaults.standard.string(forKey: ProfileScope.anchorKey)
        UserDefaults.standard.set(Self.testAnchor, forKey: ProfileScope.anchorKey)
        defer {
            if let saved {
                UserDefaults.standard.set(saved, forKey: ProfileScope.anchorKey)
            } else {
                UserDefaults.standard.removeObject(forKey: ProfileScope.anchorKey)
            }
        }
        return try body()
    }

    private struct Snapshot: Sendable {
        let endpoint: String?
        let hostKey: String?
        let username: String?
        let cloudToken: String?
        let syncMode: String?
        let record: CloudAccountRecord?
    }

    private func snapshot() -> Snapshot {
        Snapshot(
            endpoint: KeychainHelper.loadEndpoint(),
            hostKey: KeychainHelper.loadHostKey(),
            username: KeychainHelper.loadUsername(),
            cloudToken: KeychainHelper.loadCloudSessionToken(),
            syncMode: UserDefaults.standard.string(forKey: SyncPreferences.Keys.modeBase),
            record: CloudAccountStore.current()
        )
    }

    private func restore(_ s: Snapshot) {
        if let endpoint = s.endpoint { try? KeychainHelper.saveEndpoint(endpoint) } else { KeychainHelper.deleteEndpoint() }
        if let hostKey = s.hostKey { try? KeychainHelper.saveHostKey(hostKey) } else { KeychainHelper.deleteHostKey() }
        if let username = s.username { try? KeychainHelper.saveUsername(username) } else { KeychainHelper.deleteUsername() }
        if let cloudToken = s.cloudToken { try? KeychainHelper.saveCloudSessionToken(cloudToken) } else { KeychainHelper.deleteCloudSessionToken() }
        if let syncMode = s.syncMode {
            UserDefaults.standard.set(syncMode, forKey: SyncPreferences.Keys.modeBase)
        } else {
            UserDefaults.standard.removeObject(forKey: SyncPreferences.Keys.modeBase)
        }
        if let record = s.record { CloudAccountStore.save(record) } else { CloudAccountStore.clear() }
    }

    @Test func storeCloudAccountUsesCustomServerPath() throws {
        try withPinnedProfile {
            let snap = snapshot()
            defer { restore(snap) }

            let token = CloudToken(
                syncURL: "https://sync.example.com",
                syncKey: "sk-1",
                accountID: "acc-1",
                email: "a@b.example",
                sessionToken: "tok-1"
            )
            try storeCloudAccount(serverBaseURL: "cloud.example.com", token: token)

            #expect(KeychainHelper.loadEndpoint() == "https://sync.example.com")
            #expect(KeychainHelper.loadHostKey() == "sk-1")
            #expect(KeychainHelper.loadUsername() == "a@b.example")
            #expect(KeychainHelper.loadCloudSessionToken() == "tok-1")
            #expect(CloudAccountStore.current() == CloudAccountRecord(
                id: "acc-1",
                serverBaseURL: "https://cloud.example.com",
                email: "a@b.example"
            ))
            #expect(UserDefaults.standard.string(forKey: SyncPreferences.Keys.modeBase) == SyncMode.custom.rawValue)
        }
    }

    @Test func storeCloudAccountRejectsInsecureSyncURL() {
        withPinnedProfile {
            let snap = snapshot()
            defer { restore(snap) }

            let token = CloudToken(
                syncURL: "http://sync.example.com",
                syncKey: "sk-1",
                accountID: "acc-1",
                email: "a@b.example",
                sessionToken: "tok-1"
            )
            #expect(throws: SyncEndpoint.ValidationError.self) {
                try storeCloudAccount(serverBaseURL: "https://cloud.example.com", token: token)
            }
            // Nothing was stored.
            #expect(KeychainHelper.loadEndpoint() == snap.endpoint)
            #expect(CloudAccountStore.current() == snap.record)
        }
    }

    @Test func forgetCloudAccountDropsOnlyTheCloudItems() throws {
        try withPinnedProfile {
            let snap = snapshot()
            defer { restore(snap) }

            let token = CloudToken(
                syncURL: "https://sync.example.com",
                syncKey: "sk-1",
                accountID: "acc-1",
                email: "a@b.example",
                sessionToken: "tok-1"
            )
            try storeCloudAccount(serverBaseURL: "https://cloud.example.com", token: token)
            forgetCloudAccount()

            // Sign-out and server switches handle the sync credentials;
            // forgetting only removes what marks the account as cloud.
            #expect(KeychainHelper.loadCloudSessionToken() == nil)
            #expect(CloudAccountStore.current() == nil)
            #expect(KeychainHelper.loadEndpoint() == "https://sync.example.com")
        }
    }

    @Test func removeCloudAccountLocallyClearsCredentialsAndRecord() throws {
        try withPinnedProfile {
            let snap = snapshot()
            defer { restore(snap) }

            let token = CloudToken(
                syncURL: "https://sync.example.com",
                syncKey: "sk-1",
                accountID: "acc-1",
                email: "a@b.example",
                sessionToken: "tok-1"
            )
            try storeCloudAccount(serverBaseURL: "https://cloud.example.com", token: token)
            removeCloudAccountLocally()

            #expect(KeychainHelper.loadEndpoint() == nil)
            #expect(KeychainHelper.loadHostKey() == nil)
            #expect(KeychainHelper.loadUsername() == nil)
            #expect(KeychainHelper.loadCloudSessionToken() == nil)
            #expect(CloudAccountStore.current() == nil)
            #expect(UserDefaults.standard.string(forKey: SyncPreferences.Keys.modeBase) == SyncMode.local.rawValue)
        }
    }
}
