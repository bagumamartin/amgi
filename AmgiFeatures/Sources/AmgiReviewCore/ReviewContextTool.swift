package import AmgiAppCore
package import AnkiKit
import Foundation

/// `get_review_context`: the live review session, served from
/// `ReviewSessionContext`. The Rust core cannot answer it (it knows nothing
/// of what is on screen), so every host — the Mac MCP server and the in-app
/// assistant — serves it from here.
package enum ReviewContextTool {
    package static let name = "get_review_context"

    /// The live snapshot, only if it belongs to `profile`'s open collection.
    package static func snapshot(for profile: ProfileContext) -> ReviewSessionSnapshot? {
        guard let snapshot = ReviewSessionContext.shared.currentSnapshot(),
              snapshot.profileID == nil || snapshot.profileID == profile.id,
              snapshot.profileSelectionID == nil || snapshot.profileSelectionID == profile.selectionID
        else { return nil }
        return snapshot
    }

    /// The tool's answer. `currentDeckName` is the full name of the deck the
    /// card on screen sits in, when the host could look it up.
    package static func response(
        _ snapshot: ReviewSessionSnapshot?, currentDeckName: String? = nil
    ) throws -> AgentToolCallResponse {
        guard let snapshot else { throw AgentToolError.unavailable }
        let scope = snapshot.isAllDecksScope ? "All Decks" : snapshot.deckName
        let answered: [ToolJSON] = snapshot.answered.map { answer in
            ["card_id": .number(Double(answer.cardId)), "rating": .string(answer.rating), "at_ms": .number(Double(answer.atMs))]
        }
        var fields: [String: ToolJSON] = [
            "scope": .string(scope),
            "deck_id": .number(Double(snapshot.deckId)),
            "is_all_decks_scope": .bool(snapshot.isAllDecksScope),
            "current_card_id": snapshot.currentCardId.map { .number(Double($0)) } ?? .null,
            "current_note_id": snapshot.currentNoteId.map { .number(Double($0)) } ?? .null,
            "current_deck_id": snapshot.currentDeckId.map { .number(Double($0)) } ?? .null,
            "card_ordinal": .number(Double(snapshot.cardOrdinal)),
            "is_answer_revealed": .bool(snapshot.isAnswerRevealed),
            "queue_remaining": .number(Double(snapshot.queueRemaining)),
            "remaining_new": .number(Double(snapshot.remainingNew)),
            "remaining_learning": .number(Double(snapshot.remainingLearning)),
            "remaining_review": .number(Double(snapshot.remainingReview)),
            "reviewed": .number(Double(snapshot.reviewed)),
            "correct": .number(Double(snapshot.correct)),
            "streak": .number(Double(snapshot.streak)),
            "session_time_seconds": .number(Double(snapshot.sessionTimeMs / 1000)),
            "is_finished": .bool(snapshot.isFinished),
            "is_waiting_for_learning": .bool(snapshot.isWaitingForLearning),
            "answered": .array(answered),
        ]
        if let currentDeckName { fields["current_deck"] = .string(currentDeckName) }
        return AgentToolCallResponse(
            status: .ok,
            tool: name,
            structured: .object(fields),
            text: summary(snapshot, currentDeckName: currentDeckName, answers: 20)
        )
    }

    /// The session in plain lines, for a tool result or a chat context.
    package static func summary(_ snapshot: ReviewSessionSnapshot, currentDeckName: String?, answers: Int) -> String {
        let scope = snapshot.isAllDecksScope ? "All Decks" : snapshot.deckName
        var lines = ["review session started from: \(scope) (deck id \(snapshot.deckId))"]
        if let currentDeckName {
            lines.append("current card's own deck: \(currentDeckName) (deck id \(snapshot.currentDeckId.map(String.init) ?? "?"))")
        }
        lines.append(snapshot.currentCardId.map {
            "current card: id \($0), note id \(snapshot.currentNoteId.map(String.init) ?? "?"), answer \(snapshot.isAnswerRevealed ? "revealed" : "hidden")"
        } ?? "current card: none (between cards)")
        lines.append("left today in this session: \(snapshot.remainingNew) new, \(snapshot.remainingLearning) learning, \(snapshot.remainingReview) review")
        let accuracy = snapshot.reviewed > 0 ? " (\(snapshot.correct * 100 / snapshot.reviewed)%)" : ""
        let minutes = snapshot.sessionTimeMs / 60_000
        let seconds = (snapshot.sessionTimeMs / 1000) % 60
        lines.append("this session so far: \(snapshot.reviewed) answered, \(snapshot.correct) correct\(accuracy), streak \(snapshot.streak), \(minutes)m \(seconds)s answering")
        if snapshot.isFinished { lines.append("the session is finished: nothing left today in its scope") }
        if snapshot.isWaitingForLearning { lines.append("waiting for learning cards to come due") }
        if !snapshot.answered.isEmpty, answers > 0 {
            let counts = Dictionary(grouping: snapshot.answered, by: \.rating).mapValues(\.count)
            lines.append("ratings: " + ["again", "hard", "good", "easy"].map { "\($0) \(counts[$0] ?? 0)" }.joined(separator: ", "))
            lines.append("answered (oldest first, last \(min(answers, snapshot.answered.count))):")
            for answer in snapshot.answered.suffix(answers) {
                lines.append("  card \(answer.cardId): \(answer.rating)")
            }
        }
        return lines.joined(separator: "\n")
    }
}
