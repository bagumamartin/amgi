import AmgiAppCore
import AmgiAppShared
import AmgiReviewCore
import AnkiKit
import AnkiServices
import Dependencies
import Foundation
import Testing
@testable import AmgiAppShared
@testable import AnkiServices

// MARK: - Fixture

private func runnerFixtureManifest() throws -> AgentToolManifest {
    let url = try #require(Bundle.module.url(forResource: "tool-manifest-fixture", withExtension: "json"))
    return try JSONDecoder().decode(AgentToolManifest.self, from: Data(contentsOf: url))
}

/// Tests for the shared plan/commit runner both the assistant and the MCP
/// server use: reads run once; writes plan then commit with the plan token
/// (destructive adds confirm: true); commits during a review refuse only the card
/// on screen; a declined proposal never commits.
@Suite("Shared agent tool runner") @MainActor
struct AgentToolRunnerTests {
    private final class FakeCore: @unchecked Sendable {
        var requests: [AgentToolCallRequest] = []
        var handler: (AgentToolCallRequest) throws -> AgentToolCallResponse = { _ in
            throw AgentToolError.unavailable
        }
    }

    private func withFake(_ fake: FakeCore, _ operation: () async throws -> Void) async rethrows {
        try await withDependencies {
            $0.agentToolsService = AgentToolsService(
                listManifest: { throw AgentToolError.unavailable },
                call: { request in
                    fake.requests.append(request)
                    return try fake.handler(request)
                }
            )
            $0.collectionStore = CollectionStore()
        } operation: {
            try await operation()
        }
    }

    private func makeRunner() -> AgentToolRunner {
        let runner = AgentToolRunner()
        runner.reviewCoordinator = ReviewSessionCoordinator()
        return runner
    }

    @Test("a read runs once, commit false")
    func readRuns() async throws {
        let fake = FakeCore()
        fake.handler = { request in
            #expect(request.tool == "deck_tree" && request.commit == false)
            return AgentToolCallResponse(status: .ok, tool: "deck_tree", structured: ["decks": []], text: "3 decks")
        }
        let entry = try #require(try runnerFixtureManifest().entry(named: "deck_tree"))
        try await withFake(fake) {
            let result = try await makeRunner().run(entry: entry, args: [:], tier: .read) { _, _ in true }
            #expect(!result.declined)
            #expect(result.response.status == .ok)
            #expect(fake.requests.count == 1)
        }
    }

    @Test("a write plans, then commits with the plan token; destructive adds confirm")
    func writePlansThenCommits() async throws {
        let fake = FakeCore()
        fake.handler = { request in
            if request.commit {
                #expect(request.planToken == "tok-1")
                #expect(request.args["confirm"]?.bool == true)
                return AgentToolCallResponse(status: .committed, tool: request.tool, structured: ["done": true], text: "deleted")
            }
            return AgentToolCallResponse(status: .proposed, tool: request.tool, planToken: "tok-1", structured: [:], text: "will delete")
        }
        let entry = try #require(try runnerFixtureManifest().entry(named: "delete_deck"))
        #expect(entry.effect == .destructive)
        try await withFake(fake) {
            let result = try await makeRunner().run(entry: entry, args: ["deck": "X"], tier: .full) { _, _ in true }
            #expect(result.response.status == .committed)
            #expect(fake.requests.count == 2)
            #expect(fake.requests[0].commit == false)
            #expect(fake.requests[1].commit == true && fake.requests[1].planToken == "tok-1")
        }
    }

    @Test("a declined proposal never commits")
    func declinedNeverCommits() async throws {
        let fake = FakeCore()
        fake.handler = { request in
            AgentToolCallResponse(status: .proposed, tool: request.tool, planToken: "tok", structured: [:], text: "plan")
        }
        let entry = try #require(try runnerFixtureManifest().entry(named: "create_deck"))
        try await withFake(fake) {
            let result = try await makeRunner().run(entry: entry, args: ["name": "X"], tier: .write) { _, _ in false }
            #expect(result.declined)
            #expect(fake.requests.count == 1)
            #expect(fake.requests[0].commit == false)
        }
    }

    @Test("a write unrelated to the reviewed card commits during a review")
    func commitsDuringReview() async throws {
        let fake = FakeCore()
        fake.handler = { request in
            if request.commit {
                return AgentToolCallResponse(status: .ok, tool: request.tool, structured: [:], text: "done")
            }
            return AgentToolCallResponse(status: .proposed, tool: request.tool, planToken: "tok", structured: [:], text: "plan")
        }
        let entry = try #require(try runnerFixtureManifest().entry(named: "create_deck"))
        try await withFake(fake) {
            let runner = makeRunner()
            _ = try runner.reviewCoordinator.acquireSession(
                sessionID: UUID(),
                profile: ProfileContext(id: "p", displayName: "P", selectionID: UUID())
            )
            _ = try await runner.run(entry: entry, args: ["name": "X"], tier: .write) { _, _ in true }
            #expect(fake.requests.count == 2)
            #expect(fake.requests[1].commit)
        }
    }

    @Test("writes to the card on screen, engine undo and deck deletion conflict with a review")
    func reviewConflicts() {
        let snapshot = ReviewSessionSnapshot(
            deckId: 1, deckName: "D", isAllDecksScope: false,
            currentCardId: 10, currentNoteId: 20, cardOrdinal: 0, queueRemaining: 3,
            isFinished: false, reviewed: 0, correct: 0, streak: 0,
            remainingNew: 0, remainingLearning: 0, remainingReview: 3, answered: []
        )
        #expect(AgentToolRunner.reviewConflict(tool: "update_note_fields", args: ["note_id": 20], snapshot: snapshot) != nil)
        #expect(AgentToolRunner.reviewConflict(tool: "add_tags", args: ["note_ids": [5, 20]], snapshot: snapshot) != nil)
        #expect(AgentToolRunner.reviewConflict(tool: "set_card_flags", args: ["card_ids": [10]], snapshot: snapshot) != nil)
        #expect(AgentToolRunner.reviewConflict(tool: "undo_last_action", args: [:], snapshot: snapshot) != nil)
        #expect(AgentToolRunner.reviewConflict(tool: "delete_deck", args: ["deck": "X"], snapshot: snapshot) != nil)
        #expect(AgentToolRunner.reviewConflict(tool: "update_note_fields", args: ["note_id": 21], snapshot: snapshot) == nil)
        #expect(AgentToolRunner.reviewConflict(tool: "set_card_flags", args: ["card_ids": [11]], snapshot: snapshot) == nil)
        #expect(AgentToolRunner.reviewConflict(tool: "add_note", args: [:], snapshot: snapshot) == nil)
    }

    @Test("a commit conflict propagates as the typed error")
    func conflictPropagates() async throws {
        let fake = FakeCore()
        fake.handler = { request in
            if request.commit { throw AgentToolError.conflict }
            return AgentToolCallResponse(status: .proposed, tool: request.tool, planToken: "tok", structured: [:], text: "plan")
        }
        let entry = try #require(try runnerFixtureManifest().entry(named: "create_deck"))
        try await withFake(fake) {
            await #expect(throws: AgentToolError.self) {
                _ = try await makeRunner().run(entry: entry, args: ["name": "X"], tier: .write) { _, _ in true }
            }
        }
    }
}
