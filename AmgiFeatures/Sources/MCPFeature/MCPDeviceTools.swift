#if os(macOS)
import AmgiReviewCore
package import AnkiKit
import Foundation

/// The device-only manifest tools the Rust core cannot serve itself. In the
/// app process these are served from live in-process state; `get_review_context`
/// reads the published review-session snapshot. Anything not handled here
/// returns nil and falls through to the core (which serves the remaining
/// non-portable reads itself).
package enum MCPDeviceTools {
    package static func response(for entry: AgentToolManifestEntry) async throws -> AgentToolCallResponse? {
        guard entry.name == "get_review_context" else { return nil }
        guard let snapshot = ReviewSessionContext.shared.currentSnapshot() else {
            throw AgentToolError.unavailable
        }
        let answered: [ToolJSON] = snapshot.answered.map { answer in
            ["card_id": .number(Double(answer.cardId)), "rating": .string(answer.rating), "at_ms": .number(Double(answer.atMs))]
        }
        let structured: ToolJSON = [
            "scope": .string(snapshot.isAllDecksScope ? "All Decks" : snapshot.deckName),
            "deck_id": .number(Double(snapshot.deckId)),
            "is_all_decks_scope": .bool(snapshot.isAllDecksScope),
            "current_card_id": snapshot.currentCardId.map { .number(Double($0)) } ?? .null,
            "current_note_id": snapshot.currentNoteId.map { .number(Double($0)) } ?? .null,
            "card_ordinal": .number(Double(snapshot.cardOrdinal)),
            "is_answer_revealed": .bool(snapshot.isAnswerRevealed),
            "queue_remaining": .number(Double(snapshot.queueRemaining)),
            "remaining_new": .number(Double(snapshot.remainingNew)),
            "remaining_learning": .number(Double(snapshot.remainingLearning)),
            "remaining_review": .number(Double(snapshot.remainingReview)),
            "reviewed": .number(Double(snapshot.reviewed)),
            "correct": .number(Double(snapshot.correct)),
            "streak": .number(Double(snapshot.streak)),
            "is_finished": .bool(snapshot.isFinished),
            "answered": .array(answered),
        ]
        var lines = [
            "scope: \(snapshot.isAllDecksScope ? "All Decks" : snapshot.deckName) (deckId \(snapshot.deckId))",
            snapshot.currentCardId.map { "current card: id \($0), noteId \(snapshot.currentNoteId.map(String.init) ?? "?"), template ordinal \(snapshot.cardOrdinal)" }
                ?? "current card: none (between cards)",
            "answer: \(snapshot.isAnswerRevealed ? "revealed (back side visible)" : "hidden (front/question side)")",
            "queue: \(snapshot.queueRemaining) remaining after current — new:\(snapshot.remainingNew) learning:\(snapshot.remainingLearning) review:\(snapshot.remainingReview)",
            "session: \(snapshot.reviewed) answered, \(snapshot.correct) correct, streak \(snapshot.streak)\(snapshot.isFinished ? ", FINISHED" : "")",
        ]
        if !snapshot.answered.isEmpty {
            lines.append("answered this session (oldest first):")
            for answer in snapshot.answered.suffix(20) {
                lines.append("  card \(answer.cardId) — \(answer.rating)")
            }
            if snapshot.answered.count > 20 {
                lines.append("  … (\(snapshot.answered.count - 20) earlier answers omitted)")
            }
        }
        return AgentToolCallResponse(
            status: .ok,
            tool: entry.name,
            structured: structured,
            text: lines.joined(separator: "\n")
        )
    }
}
#endif
