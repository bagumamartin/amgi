import Foundation
import Testing
@testable import AssistantFeature

@Suite("Cloud AI consent gate (App Store 5.1.2(i))")
struct AssistantCloudConsentTests {
    /// A consent store over a throwaway defaults suite — a fresh install.
    private func freshConsent() -> AssistantCloudConsent {
        AssistantCloudConsent(defaults: UserDefaults(suiteName: "amgi.tests.consent.\(UUID().uuidString)")!)
    }

    private func isConsentRequired(_ error: any Error, _ provider: AssistantProvider) -> Bool {
        guard case .consentRequired(let consented)? = error as? AssistantCloudError else { return false }
        return consented == provider
    }

    @Test("missing consent: the gate throws a typed error naming the provider")
    func missingConsentThrows() {
        let consent = freshConsent()
        #expect(!consent.hasConsent(for: .chatGPT))
        do {
            try consent.requireConsent(for: .chatGPT)
            Issue.record("expected consentRequired")
        } catch {
            #expect(isConsentRequired(error, .chatGPT))
        }
    }

    @Test("missing consent: the network stream refuses before any request is sent")
    func streamRefusesWithoutConsent() async {
        let consent = freshConsent()
        let request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        do {
            for try await _ in AssistantCloudClient.stream(request, provider: .openAI, consent: consent) {}
            Issue.record("expected the stream to refuse")
        } catch {
            // consentRequired is thrown before URLSession is touched, so no
            // request can have been sent.
            #expect(isConsentRequired(error, .openAI))
        }
    }

    @Test("granted consent lets the turn proceed, and persists across launches")
    func grantedProceedsAndPersists() throws {
        let defaults = UserDefaults(suiteName: "amgi.tests.consent.\(UUID().uuidString)")!
        let consent = AssistantCloudConsent(defaults: defaults)
        consent.grant(.anthropic)
        try consent.requireConsent(for: .anthropic)
        // A fresh store over the same defaults — the next launch — still consents.
        let reloaded = AssistantCloudConsent(defaults: defaults)
        #expect(reloaded.hasConsent(for: .anthropic))
        try reloaded.requireConsent(for: .anthropic)
    }

    @Test("consent is recorded per provider")
    func perProvider() {
        let consent = freshConsent()
        consent.grant(.openAI)
        #expect(consent.hasConsent(for: .openAI))
        #expect(!consent.hasConsent(for: .anthropic))
        do {
            try consent.requireConsent(for: .anthropic)
            Issue.record("expected consentRequired for anthropic")
        } catch {
            #expect(isConsentRequired(error, .anthropic))
        }
    }

    @Test("on-device Apple Intelligence never requires consent")
    func onDeviceExempt() throws {
        let consent = freshConsent()
        try consent.requireConsent(for: .apple)
        #expect(!consent.hasConsent(for: .apple))
    }

    @Test("revoking resets consent and blocks again")
    func revokedBlocksAgain() {
        let consent = freshConsent()
        consent.grant(.chatGPT)
        #expect(consent.hasConsent(for: .chatGPT))
        consent.revoke(.chatGPT)
        #expect(!consent.hasConsent(for: .chatGPT))
        do {
            try consent.requireConsent(for: .chatGPT)
            Issue.record("expected consentRequired after revoke")
        } catch {
            #expect(isConsentRequired(error, .chatGPT))
        }
    }

    @Test("the typed error names the provider in plain words")
    func errorNamesProvider() {
        let message = AssistantCloudError.consentRequired(.anthropic).errorDescription ?? ""
        #expect(message.contains("Claude"))
    }
}
