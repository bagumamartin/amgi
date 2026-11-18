import Foundation

/// Explicit, per-provider consent before any collection text leaves the
/// device for a cloud AI provider (App Store guideline 5.1.2(i)).
///
/// Consent is recorded persistently per provider, the same way the other
/// assistant preferences are (a `UserDefaults.standard` key per provider,
/// as in ``AssistantProviderStore``). Apple's on-device model is exempt:
/// nothing is sent anywhere, so it never asks.
struct AssistantCloudConsent: @unchecked Sendable {
    /// Shared store over the app's standard defaults.
    static let shared = AssistantCloudConsent(defaults: .standard)

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// One recorded consent: which provider, and when it was given.
    private struct Record: Codable, Sendable {
        let provider: AssistantProvider
        let grantedAt: Date
    }

    private func key(_ provider: AssistantProvider) -> String {
        "assistant.cloudConsent.\(provider.rawValue)"
    }

    func hasConsent(for provider: AssistantProvider) -> Bool {
        guard let data = defaults.data(forKey: key(provider)) else { return false }
        // The provider is part of the record, so a rawValue collision can
        // never read another provider's consent.
        return (try? JSONDecoder().decode(Record.self, from: data))?.provider == provider
    }

    func grant(_ provider: AssistantProvider) {
        guard provider.isCloud else { return }
        let record = Record(provider: provider, grantedAt: Date())
        defaults.set(try? JSONEncoder().encode(record), forKey: key(provider))
    }

    /// Resets consent for the provider; the next cloud turn asks again.
    func revoke(_ provider: AssistantProvider) {
        defaults.removeObject(forKey: key(provider))
    }

    /// The engine-path gate: throws ``AssistantCloudError/consentRequired(_:)``
    /// unless the provider runs on-device or its consent is recorded. Every
    /// cloud request passes through here, so no code path can bypass it.
    func requireConsent(for provider: AssistantProvider) throws {
        guard provider.isCloud, !hasConsent(for: provider) else { return }
        throw AssistantCloudError.consentRequired(provider)
    }
}
