import AmgiReviewCore
import AnkiKit
import Foundation
import Testing
@testable import AssistantFeature

@Suite("Assistant app-state context")
struct AssistantAppStateTests {
    private func node(_ id: Int64, _ path: String, _ children: [DeckTreeNode] = []) -> DeckTreeNode {
        DeckTreeNode(
            id: DeckID(id), name: path.components(separatedBy: "::").last!, fullName: path,
            counts: DeckCounts(newCount: 1, learnCount: 2, reviewCount: 3), children: children
        )
    }

    private var tree: [DeckTreeNode] {
        [
            node(1, "Pharmacology", [
                node(2, "Pharmacology::Pharmacology I"),
                node(3, "Pharmacology::Pharmacology II", [
                    node(4, "Pharmacology::Pharmacology II::Mid-term I"),
                    node(5, "Pharmacology::Pharmacology II::Mid-Term II"),
                ]),
            ]),
            node(9, "Test Deck"),
        ]
    }

    @Test("a subdeck is shown with its parent, siblings and own subdecks, ids included")
    @MainActor func treeAroundSubdeck() throws {
        let path = try #require(AssistantToolbox.path(to: 3, in: tree))
        #expect(path.map(\.id.rawValue) == [1, 3])
        let text = AssistantToolbox.treeAround(path, compact: false)
        #expect(text.contains("Deck in focus: Pharmacology::Pharmacology II (id 3)"))
        #expect(text.contains("- Pharmacology [id 1] (1/2/3) ← parent"))
        #expect(text.contains("- Pharmacology I [id 2] (1/2/3) (sibling)"))
        #expect(text.contains("- Pharmacology II [id 3] (1/2/3) ← THIS DECK"))
        #expect(text.contains("- Mid-term I [id 4] (1/2/3) (subdeck)"))
        #expect(!text.contains("Test Deck"))
    }

    @Test("a top-level deck has no parent and lists its subdecks")
    @MainActor func treeAroundTopLevel() throws {
        let path = try #require(AssistantToolbox.path(to: 1, in: tree))
        let text = AssistantToolbox.treeAround(path, compact: true)
        #expect(!text.contains("parent"))
        #expect(text.contains("Pharmacology [id 1] (1/2/3) ← THIS DECK"))
        #expect(text.contains("Pharmacology II [id 3] (1/2/3) (subdeck)"))
    }

    @Test("get_review_context names the scope, the card's own deck and the session so far")
    func reviewContext() throws {
        let snapshot = ReviewSessionSnapshot(
            deckId: 1, deckName: "Pharmacology", isAllDecksScope: false,
            currentCardId: 100, currentNoteId: 200, cardOrdinal: 0, queueRemaining: 5, isFinished: false,
            reviewed: 4, correct: 3, streak: 2, remainingNew: 1, remainingLearning: 2, remainingReview: 3,
            answered: [.init(cardId: 7, rating: "again", atMs: 0), .init(cardId: 8, rating: "good", atMs: 1)],
            currentDeckId: 4, sessionTimeMs: 125_000
        )
        let response = try ReviewContextTool.response(snapshot, currentDeckName: "Pharmacology::Pharmacology II::Mid-term I")
        #expect(response.text.contains("started from: Pharmacology (deck id 1)"))
        #expect(response.text.contains("current card's own deck: Pharmacology::Pharmacology II::Mid-term I (deck id 4)"))
        #expect(response.text.contains("4 answered, 3 correct (75%), streak 2, 2m 5s answering"))
        #expect(response.text.contains("again 1, hard 0, good 1, easy 0"))
        #expect(throws: AgentToolError.unavailable) { try ReviewContextTool.response(nil) }
    }

    @Test("the instructions explain the app-state block whether or not anything is attached")
    func instructions() {
        #expect(AssistantInstructions.make([], cloud: true, inline: true).contains("THIS DECK"))
        #expect(AssistantInstructions.make([], cloud: false).contains("app-state"))
    }
}
