public import Foundation

/// Process-wide handle to the review session currently driving the shared
/// scheduler, so App Intents (answer / reveal by voice) can act on the
/// review the user is looking at. The registry holds the session weakly and
/// only ever the lease-owning session: registration happens when
/// `ReviewSession` acquires its activity lease and is revoked on release,
/// end, and deinit — all owner-checked by session ID so a closing window can
/// never unregister the session that replaced it.
@MainActor
public final class ActiveReviewSessionRegistry {
    public static let shared = ActiveReviewSessionRegistry()

    private var sessionID: UUID?
    private weak var session: ReviewSession?

    public init() {}

    public var current: ReviewSession? { session }

    public func register(_ session: ReviewSession) {
        sessionID = session.sessionID
        self.session = session
    }

    public func unregister(sessionID: UUID) {
        guard self.sessionID == sessionID else { return }
        self.sessionID = nil
        self.session = nil
    }
}
