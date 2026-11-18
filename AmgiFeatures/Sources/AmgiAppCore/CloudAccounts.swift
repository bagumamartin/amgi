public import Foundation
import AnkiKit

/// The single place that decides whether Ijuka Cloud accounts are
/// available in this build. Cloud accounts (Phase 5 "Server v1: sync")
/// are OFF by default: with the flag off the app has no cloud rows,
/// strings, or network calls anywhere, and behaves exactly as before.
///
/// The owner can flip the flag in a DEBUG build only, either through
/// the `amgi.debug.cloudAccounts.enabled` UserDefaults key or the
/// `-amgi-cloud-accounts` launch argument. Release builds compile the
/// override out, so a shipped build can never expose the cloud paths.
public enum CloudAccounts {
    /// UserDefaults key for the DEBUG-only override.
    public static let userDefaultsOverrideKey = "amgi.debug.cloudAccounts.enabled"

    /// Launch argument for the DEBUG-only override.
    public static let launchArgumentOverride = "-amgi-cloud-accounts"

    public static var isEnabled: Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: userDefaultsOverrideKey) {
            return true
        }
        if ProcessInfo.processInfo.arguments.contains(launchArgumentOverride) {
            return true
        }
        #endif
        return false
    }
}

/// The sync account types the setup UI offers. "Custom Sync Server" is
/// always available; "Ijuka Cloud" appears only while
/// `CloudAccounts.isEnabled` is true, so with the flag off the list —
/// and therefore the UI fed by it — is exactly what it was before.
public enum SyncAccountOption: String, CaseIterable, Identifiable, Sendable {
    case customServer
    case ijukaCloud

    public var id: String { rawValue }

    /// Localized title for the picker row.
    public var title: String {
        switch self {
        case .customServer: return L10n.text("Custom Sync Server")
        case .ijukaCloud: return L10n.text("Ijuka Cloud")
        }
    }

    /// The account types offered in Accounts settings right now.
    public static var available: [SyncAccountOption] {
        CloudAccounts.isEnabled ? allCases : [.customServer]
    }
}

/// Non-secret metadata for the Ijuka Cloud account bound to the active
/// profile. The secrets (sync key, session token) live in the Keychain
/// through `KeychainHelper`; this record only says *that* the current
/// profile's sync account is a cloud account and where its API lives,
/// which is what the "Delete cloud account" action needs.
public struct CloudAccountRecord: Codable, Hashable, Sendable, Identifiable {
    /// The server-side account id, as returned by the token exchange.
    public var id: String
    /// Normalized `https://` base URL of the cloud server's API.
    public var serverBaseURL: String
    /// The account email, also stored as the sync username.
    public var email: String

    public init(id: String, serverBaseURL: String, email: String) {
        self.id = id
        self.serverBaseURL = serverBaseURL
        self.email = email
    }
}

/// Per-profile registry of the cloud account, keyed off the same
/// `ProfileScope` anchor as sync preferences and keychain items, so a
/// profile switch never shows another profile's cloud account.
public enum CloudAccountStore: Sendable {
    private static let base = "amgi.cloudAccount"

    private static func key() -> String {
        "\(base)__\(ProfileScope.current())"
    }

    /// The cloud account record for the active profile, if its sync
    /// account is an Ijuka Cloud account.
    public static func current() -> CloudAccountRecord? {
        guard let data = UserDefaults.standard.data(forKey: key()),
              let record = try? JSONDecoder().decode(CloudAccountRecord.self, from: data)
        else { return nil }
        return record
    }

    public static func save(_ record: CloudAccountRecord) {
        if let data = try? JSONEncoder().encode(record) {
            UserDefaults.standard.set(data, forKey: key())
        }
    }

    public static func clear() {
        UserDefaults.standard.removeObject(forKey: key())
    }
}
