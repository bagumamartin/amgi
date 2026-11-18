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
/// (destructive adds confirm: true); commits refuse while a review session is
/// active; a declined proposal never commits.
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

    @Test("a commit is refused while a review session is active")
    func guardActiveSession() async throws {
        let fake = FakeCore()
        fake.handler = { request in
            AgentToolCallResponse(status: .proposed, tool: request.tool, planToken: "tok", structured: [:], text: "plan")
        }
        let entry = try #require(try runnerFixtureManifest().entry(named: "create_deck"))
        try await withFake(fake) {
            let runner = makeRunner()
            let coordinator = runner.reviewCoordinator
            _ = try coordinator.acquireSession(
                sessionID: UUID(),
                profile: ProfileContext(id: "p", displayName: "P", selectionID: UUID())
            )
            do {
                _ = try await runner.run(entry: entry, args: ["name": "X"], tier: .write) { _, _ in true }
                Issue.record("expected the review-session guard to throw")
            } catch let error as AgentToolError {
                guard case .invalidInput = error else {
                    Issue.record("expected .invalidInput, got \(error)")
                    return
                }
            }
            #expect(fake.requests.count == 1)  // plan only, no commit
        }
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
