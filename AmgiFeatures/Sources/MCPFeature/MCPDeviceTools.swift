#if os(macOS)
import AmgiReviewCore
import AmgiAppCore
import Dependencies
import AnkiClients
package import AnkiKit
import Foundation

/// The device-only manifest tools the Rust core cannot serve itself. In the
/// app process these are served from live in-process state; `get_review_context`
/// reads the published review-session snapshot. Anything not handled here
/// returns nil and falls through to the core (which serves the remaining
/// non-portable reads itself).
package enum MCPDeviceTools {
    package static func response(for entry: AgentToolManifestEntry) async throws -> AgentToolCallResponse? {
        guard entry.name == ReviewContextTool.name else { return nil }
        let snapshot = ReviewContextTool.snapshot(for: await AccountStore.shared.selectedContext)
        var deckName: String?
        if let id = snapshot?.currentDeckId {
            @Dependency(\.deckClient) var decks
            deckName = try? await decks.fetchAll().first { $0.id.rawValue == id }?.name
        }
        return try ReviewContextTool.response(snapshot, currentDeckName: deckName)
    }
}
#endif
