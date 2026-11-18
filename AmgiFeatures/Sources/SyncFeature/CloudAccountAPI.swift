package import Foundation
import AmgiAppCore
import AnkiSync

// MARK: - Planned client contract (Phase 5 "Server v1: sync")
//
// ijuka-server does not exist yet. This file is the app side of a
// minimal, explicit client contract for it; the server must implement
// exactly these endpoints. Everything here is behind
// `CloudAccounts.isEnabled`, which is off by default.
//
// Base URL. The user enters a server address in the sign-in sheet
// (prefilled from `officialServerBaseURL` when that constant is set; it
// is nil today, so the field is required). The address is normalized
// with `SyncEndpoint.normalized`, so it must be `https://`.
//
//   GET  {base}/.well-known/ijuka-cloud
//        200, application/json:
//          { "name": String,
//            "sync_url": String,          // absolute https Anki sync endpoint
//            "login_url": String,         // absolute or server-relative web login
//            "delete_account_url": String }
//
//   POST {base}/api/app/token
//        body: { "code": String }         // the ?code= from the callback
//        200, application/json:
//          { "sync_url": String, "sync_key": String,
//            "account_id": String, "email": String,
//            "session_token": String }    // bearer token for DELETE below
//        any other status is a failure (401 = bad/expired code).
//
//   DELETE {base}/api/account            // or delete_account_url from discovery
//        Authorization: Bearer <session_token>
//        2xx = account deleted; anything else is a failure and the local
//        account is kept.
//
// Callback. The web login redirects to `ijuka-cloud://auth?code=…`,
// which `ASWebAuthenticationSession` catches itself and hands to the
// app, so no URL scheme is registered in Info.plist.
//
// Storage. A successful exchange is stored through the *existing*
// custom-sync-server path — endpoint, host key (the sync key), and
// username in the Keychain via `KeychainHelper`, plus `syncMode =
// .custom` — so sync code does not change. The cloud session token and
// the account metadata go through `KeychainHelper.saveCloudSessionToken`
// and `CloudAccountStore`.
//
// Store policy. The server's web login must offer Sign in with Apple as
// the first option: as soon as the app offers a third-party login to an
// account the operator runs, App Store guideline 4.8 requires an
// equivalent privacy-focused login. Account deletion must be possible
// from inside the app (guideline 5.1.1(v)); the delete flow lives in
// SyncSettingsView and never touches the local collection.

/// Discovery document served by `GET /.well-known/ijuka-cloud`.
package struct CloudServerDiscovery: Codable, Sendable, Equatable {
    package let name: String
    package let syncURL: String
    package let loginURL: String
    package let deleteAccountURL: String

    enum CodingKeys: String, CodingKey {
        case name
        case syncURL = "sync_url"
        case loginURL = "login_url"
        case deleteAccountURL = "delete_account_url"
    }
}

/// Token exchange response served by `POST /api/app/token`.
package struct CloudToken: Codable, Sendable, Equatable {
    package let syncURL: String
    package let syncKey: String
    package let accountID: String
    package let email: String
    package let sessionToken: String

    enum CodingKeys: String, CodingKey {
        case syncURL = "sync_url"
        case syncKey = "sync_key"
        case accountID = "account_id"
        case email
        case sessionToken = "session_token"
    }
}

package enum CloudAccountAPIError: LocalizedError, Sendable, Equatable {
    case invalidServerAddress(String)
    case requestFailed(String)
    case httpError(status: Int, path: String)
    case malformedResponse(path: String)
    case missingCode

    package var errorDescription: String? {
        switch self {
        case .invalidServerAddress:
            return "That doesn't look like a valid server address."
        case .requestFailed(let message):
            return "Couldn't reach the server: \(message)"
        case .httpError(let status, let path):
            return "Server returned \(status) for \(path)."
        case .malformedResponse(let path):
            return "Server returned an unreadable response for \(path)."
        case .missingCode:
            return "The sign-in callback carried no code."
        }
    }
}

/// Minimal HTTP client for the planned ijuka-server account API.
/// The `URLSession` is injectable so tests can stub it with a
/// `URLProtocol` and never touch the network.
package struct CloudAccountAPI: Sendable {
    /// Base URL of the official Ijuka Cloud server. Nil until the
    /// official server exists; the sign-in sheet then requires the
    /// user to enter a server address (self-hosted servers).
    package static let officialServerBaseURL: String? = nil

    /// URL scheme the server's web login redirects back to.
    package static let callbackScheme = "ijuka-cloud"

    package static let wellKnownPath = "/.well-known/ijuka-cloud"
    package static let tokenPath = "/api/app/token"
    package static let accountPath = "/api/account"

    /// The server address as entered (normalized on use).
    package let serverBaseURL: String
    package let session: URLSession

    package init(serverBaseURL: String, session: URLSession = .shared) {
        self.serverBaseURL = serverBaseURL
        self.session = session
    }

    /// Normalized `https://` base URL, or `invalidServerAddress`.
    private func baseURL() throws(CloudAccountAPIError) -> URL {
        let normalized: String
        do {
            normalized = try SyncEndpoint.normalized(serverBaseURL)
        } catch {
            throw .invalidServerAddress(serverBaseURL)
        }
        guard let url = URL(string: normalized) else {
            throw .invalidServerAddress(serverBaseURL)
        }
        return url
    }

    private func request(
        url: URL,
        method: String,
        body: (any Encodable)? = nil,
        bearerToken: String? = nil,
        pathForErrors: String
    ) async throws(CloudAccountAPIError) -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let bearerToken {
            request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            do {
                request.httpBody = try JSONEncoder().encode(body)
            } catch {
                throw CloudAccountAPIError.requestFailed(error.localizedDescription)
            }
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data
        do {
            let (payload, response) = try await session.data(for: request)
            data = payload
            guard let http = response as? HTTPURLResponse else {
                throw CloudAccountAPIError.requestFailed("not an HTTP response")
            }
            guard (200..<300).contains(http.statusCode) else {
                throw CloudAccountAPIError.httpError(status: http.statusCode, path: pathForErrors)
            }
        } catch let error as CloudAccountAPIError {
            throw error
        } catch {
            throw CloudAccountAPIError.requestFailed(error.localizedDescription)
        }
        return data
    }

    /// The API URL for `path`, resolved against the normalized base.
    private func apiURL(_ path: String) throws(CloudAccountAPIError) -> URL {
        let base = try baseURL()
        guard let url = URL(string: path, relativeTo: base)?.absoluteURL else {
            throw .invalidServerAddress(serverBaseURL)
        }
        return url
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data, path: String) throws(CloudAccountAPIError) -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw CloudAccountAPIError.malformedResponse(path: path)
        }
    }

    /// `GET /.well-known/ijuka-cloud`.
    package func discover() async throws(CloudAccountAPIError) -> CloudServerDiscovery {
        let data = try await request(
            url: try apiURL(Self.wellKnownPath),
            method: "GET",
            pathForErrors: Self.wellKnownPath
        )
        return try decode(CloudServerDiscovery.self, data, path: Self.wellKnownPath)
    }

    /// `POST /api/app/token` — exchanges the login callback code for
    /// sync credentials and a session token.
    package func exchangeCode(_ code: String) async throws(CloudAccountAPIError) -> CloudToken {
        struct Body: Encodable, Sendable { let code: String }
        let data = try await request(
            url: try apiURL(Self.tokenPath),
            method: "POST",
            body: Body(code: code),
            pathForErrors: Self.tokenPath
        )
        return try decode(CloudToken.self, data, path: Self.tokenPath)
    }

    /// `DELETE /api/account` (or the discovery's `delete_account_url`)
    /// with the session token as a bearer. Throws on any non-2xx, so the
    /// caller keeps the local account when the server-side delete failed.
    package func deleteAccount(sessionToken: String, deleteURL: String? = nil) async throws(CloudAccountAPIError) {
        if let deleteURL, let url = URL(string: deleteURL), url.scheme != nil {
            // Absolute URL from the discovery document: request it as-is.
            _ = try await request(
                url: url,
                method: "DELETE",
                bearerToken: sessionToken,
                pathForErrors: deleteURL
            )
        } else {
            _ = try await request(
                url: try apiURL(Self.accountPath),
                method: "DELETE",
                bearerToken: sessionToken,
                pathForErrors: Self.accountPath
            )
        }
    }
}

/// Parses the `ijuka-cloud://auth?code=…` callback URL.
package enum CloudCallback {
    package static func code(from url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == CloudAccountAPI.callbackScheme,
              components.host == "auth"
        else { return nil }
        return components.queryItems?.first(where: { $0.name == "code" })?.value
    }
}

/// Stores a completed cloud sign-in through the existing custom-server
/// path: the sync endpoint, sync key, and username land in the Keychain
/// exactly as a manually configured custom sync server does, and
/// `syncMode` becomes `.custom`, so sync code does not change. The cloud
/// session token and account metadata are stored alongside.
package func storeCloudAccount(serverBaseURL: String, token: CloudToken) throws {
    let syncEndpoint = try SyncEndpoint.normalized(token.syncURL)
    try KeychainHelper.saveEndpoint(syncEndpoint)
    KeychainHelper.deleteCurrentEndpoint()
    try KeychainHelper.saveHostKey(token.syncKey)
    try KeychainHelper.saveUsername(token.email)
    try KeychainHelper.saveCloudSessionToken(token.sessionToken)
    CloudAccountStore.save(
        CloudAccountRecord(
            id: token.accountID,
            serverBaseURL: syncEndpointBase(serverBaseURL),
            email: token.email
        )
    )
    UserDefaults.standard.set(SyncMode.custom.rawValue, forKey: SyncPreferences.Keys.modeBase)
}

/// The normalized base of the cloud API server, for the account record.
private func syncEndpointBase(_ serverBaseURL: String) -> String {
    (try? SyncEndpoint.normalized(serverBaseURL)) ?? serverBaseURL
}

/// Forgets that the active profile's sync account is a cloud account
/// (session token + record) without asking the server. Signing out,
/// disabling sync and switching to another server call it, so the cloud
/// rows never outlive the account they describe.
package func forgetCloudAccount() {
    KeychainHelper.deleteCloudSessionToken()
    CloudAccountStore.clear()
}

/// Removes the local side of a cloud account after the server confirmed
/// deletion — the same removal `signOut()` performs for any sync
/// account, plus the cloud-specific items. Never touches the local
/// collection.
package func removeCloudAccountLocally() {
    KeychainHelper.deleteEndpoint()
    KeychainHelper.deleteCurrentEndpoint()
    KeychainHelper.deleteHostKey()
    KeychainHelper.deleteUsername()
    KeychainHelper.deleteCloudSessionToken()
    CloudAccountStore.clear()
    UserDefaults.standard.set(SyncMode.local.rawValue, forKey: SyncPreferences.Keys.modeBase)
}
