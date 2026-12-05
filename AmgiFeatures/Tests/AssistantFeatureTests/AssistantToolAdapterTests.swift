import AmgiAppCore
import AmgiReviewCore
import AnkiKit
import AnkiServices
import Dependencies
import Foundation
import Testing
@testable import AnkiServices
@testable import AssistantFeature

// MARK: - Fixture

private func fixtureManifest() throws -> AgentToolManifest {
    let url = try #require(Bundle.module.url(forResource: "tool-manifest-fixture", withExtension: "json"))
    return try JSONDecoder().decode(AgentToolManifest.self, from: Data(contentsOf: url))
}

private func manifestSpecs() throws -> [AssistantToolSpec] {
    try fixtureManifest().tools.map { AssistantToolSpec(manifestEntry: $0) }
}

@MainActor
private func testToolbox(_ contexts: [AssistantContext]) -> AssistantToolbox {
    AssistantToolbox(
        profile: ProfileContext(id: "test", displayName: "Test", selectionID: UUID()),
        contexts: contexts
    )
}

// MARK: - Manifest → cloud schema

@Suite("Manifest adapters: cloud schemas")
struct ManifestCloudAdapterTests {
    @Test("every manifest entry becomes a cloud tool whose object schemas all define properties")
    func cloudToolsFromManifest() throws {
        let specs = try manifestSpecs()
        let tools = specs.map(ManifestAdapters.cloudTool)
        #expect(tools.count == 31)
        for (tool, spec) in zip(tools, specs) {
            #expect(tool.name == spec.name)
            #expect(tool.description == spec.description)
            #expect(tool.parameters == ManifestAdapters.jsonValue(ManifestAdapters.providerSchema(spec.inputSchema)))
            // OpenAI rejects an object schema without `properties`.
            #expect(tool.parameters["properties"]?.object != nil)
            #expect(tool.parameters["$schema"] == nil)
        }
        // Parameterless tools arrive with no `properties` at all.
        let bare = try #require(specs.first { $0.name == "ijuka" })
        #expect(bare.inputSchema["properties"] == nil)
        #expect(tools.first { $0.name == "create_deck" }?.parameters["properties"]?["name"]?["type"]?.string == "string")
    }

    @Test("strict flag is computed per tool from the schema")
    func strictSnapshot() throws {
        let specs = try manifestSpecs()
        func strict(_ name: String) -> Bool {
            ManifestAdapters.cloudTool(specs.first { $0.name == name }!).strict
        }
        // Flat, fully required, additionalProperties false → strict.
        #expect(strict("create_deck"))
        #expect(strict("get_note"))
        #expect(strict("delete_notes"))
        // Optional fields (nullable type arrays) → not strict.
        #expect(!strict("search_notes"))
        #expect(!strict("add_note")) // map-typed `fields`
        #expect(strict("deck_tree")) // empty object is strict-safe
    }

    @Test("device tools merge into the same generated cloud list")
    @MainActor
    func deviceToolsMerge() throws {
        let toolbox = testToolbox([.collection])
        let specs = try manifestSpecs() + DeviceTools.specs(toolbox: toolbox)
        let names = specs.map(\.name)
        #expect(names.contains("findNotes"))
        #expect(names.contains("makeFlashcards"))
        #expect(names.contains("openScreen"))
        #expect(names.contains("deck_tree"))
        #expect(specs.first { $0.name == "makeFlashcards" }?.effect == .write)
        #expect(specs.first { $0.name == "findNotes" }?.effect == .read)
        // fixThisCard only with a card attached; findGaps only with a reading.
        let withCard = testToolbox([.card(noteID: 1, deckID: nil)])
        #expect(DeviceTools.specs(toolbox: withCard).contains { $0.name == "fixThisCard" })
        #expect(!DeviceTools.specs(toolbox: toolbox).contains { $0.name == "fixThisCard" })
        let reader = testToolbox([.chapter(bookID: "b", bookTitle: "Dune", chapterID: 1, title: "One", text: "x")])
        #expect(DeviceTools.specs(toolbox: reader).contains { $0.name == "findGaps" })
        #expect(!DeviceTools.specs(toolbox: toolbox).contains { $0.name == "findGaps" })
    }
}

// MARK: - Manifest → on-device tools

@Suite("Manifest adapters: on-device routing and schemas") @MainActor
struct ManifestFoundationAdapterTests {
    @Test("routing picks at most 6 tools from the attached context")
    @MainActor
    func routing() throws {
        func route(_ contexts: [AssistantContext]) throws -> [AssistantToolSpec] {
            let toolbox = testToolbox(contexts)
            let specs = try manifestSpecs() + DeviceTools.specs(toolbox: toolbox)
            return ManifestAdapters.routeFoundationTools(specs, contexts: contexts)
        }
        let plain = try route([.collection])
        #expect(plain.count <= 6)
        #expect(plain.contains { $0.name == "findNotes" })
        #expect(plain.contains { $0.name == "makeFlashcards" })
        #expect(plain.contains { $0.name == "openScreen" })
        #expect(plain.contains { $0.name == "search_notes" })

        let card = try route([.card(noteID: 7, deckID: 1)])
        #expect(card.count <= 6)
        #expect(card.contains { $0.name == "fixThisCard" })
        #expect(card.contains { $0.name == "relatedCards" })
        #expect(card.contains { $0.name == "get_note" })

        let deck = try route([.deck(id: 3, name: "Bio")])
        #expect(deck.count <= 6)
        #expect(deck.contains { $0.name == "deck_counts" })

        let chapter = try route([.chapter(bookID: "b", bookTitle: "Dune", chapterID: 1, title: "One", text: "x")])
        #expect(chapter.count <= 6)
        #expect(chapter.contains { $0.name == "findGaps" })
    }

    @Test("input schemas translate into FoundationModels generation schemas")
    func generationSchemas() throws {
        let specs = try manifestSpecs()
        let createDeck = specs.first { $0.name == "create_deck" }!
        let schema = try #require(ManifestAdapters.generationSchema(for: createDeck.inputSchema))
        let encoded = try JSONDecoder().decode(
            ToolJSON.self, from: JSONEncoder().encode(schema)
        )
        let root = encoded["properties"] ?? encoded
        #expect(root["name"] != nil || encoded.serialized.contains("name"))

        // Optional (nullable) fields and enums still translate.
        for name in ["search_notes", "deck_tree", "set_card_flags", "openScreen"] {
            let input = specs.first { $0.name == name }?.inputSchema
                ?? DeviceTools.specs(toolbox: testToolbox([.collection])).first { $0.name == name }!.inputSchema
            #expect(ManifestAdapters.generationSchema(for: input) != nil, "schema for \(name)")
        }
        // Untranslatable constructs fall back to the empty object schema.
        let weird: ToolJSON = ["type": "object", "properties": ["x": ["type": "bogus"]]]
        #expect(ManifestAdapters.generationSchema(for: weird) != nil)
    }
}

// MARK: - Typed outcomes

@Suite("Typed tool outcomes")
struct AssistantToolOutcomeTests {
    @Test("activity lines and model payload are generated from the typed outcome")
    func mapping() {
        let ok = AssistantToolOutcome(
            kind: .ok, tool: "deck_tree", text: "3 decks",
            structured: ["decks": []], icon: "magnifyingglass"
        )
        #expect(ok.stepState == .done && ok.stepText == "3 decks")
        let payload = JSONValue.parse(ok.modelPayload)
        #expect(payload?["status"]?.string == "ok")
        #expect(payload?["structured"]?["decks"]?.array == [])
        #expect(payload?["tool"]?.string == "deck_tree")

        let committed = AssistantToolOutcome(kind: .committed, tool: "create_deck", text: "created deck 'X'")
        #expect(committed.stepState == .done)
        #expect(JSONValue.parse(committed.modelPayload)?["status"]?.string == "committed")

        let declined = AssistantToolOutcome(kind: .declined, tool: "create_deck", text: "")
        #expect(declined.stepState == .declined)
        #expect(declined.stepText == "Declined — nothing was saved.")

        let conflict = AssistantToolOutcome(
            kind: .failed, tool: "update_note_fields", error: .conflict
        )
        #expect(conflict.stepState == .failed)
        #expect(conflict.stepText.contains("changed"))
        let failedPayload = JSONValue.parse(conflict.modelPayload)
        #expect(failedPayload?["status"]?.string == "failed")
        #expect(failedPayload?["error"]?["kind"]?.string == "conflict")

        let invalid = AssistantToolOutcome(
            kind: .failed, tool: "set_card_flags",
            error: .invalidInput(field: "flag", reason: "must be 0-7")
        )
        #expect(invalid.stepText.contains("flag"))
        #expect(JSONValue.parse(invalid.modelPayload)?["error"]?["field"]?.string == "flag")
    }
}

// MARK: - Cloud turn driver: budget, Continue, retry

@Suite("Cloud turn driver")
struct CloudTurnDriverTests {
    private func conversation() -> CloudConversation {
        CloudConversation(
            model: AssistantModel(provider: .openAI, slug: "gpt-x", name: "GPT"),
            instructions: "", tools: [], history: [], prompt: "hi", attachments: []
        )
    }

    private final class Recorder: @unchecked Sendable {
        var streamAttempts = 0
        var failuresBeforeSuccess: [any Error] = []
        var roundsToReturn: [CloudRound] = []
        var toolCalls: [String] = []

        func streamRound(_ conversation: inout CloudConversation, _ provider: AssistantProvider) async throws -> CloudRound {
            streamAttempts += 1
            if !failuresBeforeSuccess.isEmpty {
                throw failuresBeforeSuccess.removeFirst()
            }
            if roundsToReturn.isEmpty { return CloudRound() }
            return roundsToReturn.removeFirst()
        }

        func runTools(_ conversation: CloudConversation, _ calls: [CloudToolCall]) async -> [(CloudToolCall, String)] {
            for call in calls { toolCalls.append(call.name) }
            return calls.map { ($0, #"{"status":"ok"}"#) }
        }
    }

    private func driver(
        recorder: Recorder, maxToolRounds: Int = 24,
        consent: @escaping @Sendable (AssistantProvider) throws -> Void = { _ in }
    ) -> CloudTurnDriver {
        CloudTurnDriver(
            maxToolRounds: maxToolRounds,
            retry: CloudRetryPolicy(maxAttempts: 3, sleep: { _ in }),
            streamRound: { conversation, provider in try await recorder.streamRound(&conversation, provider) },
            consent: consent,
            checkCancellation: {},
            runTools: { conversation, calls in await recorder.runTools(conversation, calls) }
        )
    }

    private func roundWithCall(_ name: String) -> CloudRound {
        var round = CloudRound()
        round.calls = [CloudToolCall(id: name, name: name, arguments: "{}")]
        return round
    }

    @Test("step budget of 24 tool rounds ends with budgetExhausted, and Continue resumes")
    func budgetAndContinue() async throws {
        let recorder = Recorder()
        recorder.roundsToReturn = (1...30).map { _ in roundWithCall("search_notes") }
        let result = try await driver(recorder: recorder).run(conversation: conversation(), provider: .openAI)
        #expect(result.0 == .budgetExhausted)
        #expect(recorder.toolCalls.count == 24)
        // The stashed conversation carries the 24 tool results; Continue runs
        // more rounds on it and finishes in prose.
        recorder.roundsToReturn = [roundWithCall("deck_tree")]
        let resumed = try await driver(recorder: recorder).run(conversation: result.1, provider: .openAI)
        #expect(resumed.0 == .finished)
        #expect(recorder.toolCalls.count == 25)
    }

    @Test("429/5xx/dropped streams retry up to 3 attempts total without replaying tool calls")
    func retryNoReplay() async throws {
        let recorder = Recorder()
        recorder.failuresBeforeSuccess = [
            AssistantCloudError.http(429, "slow down"),
            AssistantCloudError.interrupted,
        ]
        recorder.roundsToReturn = [roundWithCall("deck_tree")]
        let result = try await driver(recorder: recorder).run(conversation: conversation(), provider: .openAI)
        #expect(result.0 == .finished)
        // 3 attempts for the failing round + 1 final prose round after the
        // tool result is appended.
        #expect(recorder.streamAttempts == 4)
        // The tool call ran exactly once — the retried streams only re-sent
        // the conversation input, never the committed call.
        #expect(recorder.toolCalls == ["deck_tree"])
    }

    @Test("non-retryable errors fail immediately")
    func noRetryOnAuth() async throws {
        let recorder = Recorder()
        recorder.failuresBeforeSuccess = [AssistantCloudError.http(401, "no")]
        await #expect(throws: AssistantCloudError.self) {
            _ = try await driver(recorder: recorder).run(conversation: conversation(), provider: .openAI)
        }
        #expect(recorder.streamAttempts == 1)
        #expect(recorder.toolCalls.isEmpty)
    }

    @Test("the consent gate stops the turn before any request")
    func consentGate() async throws {
        let recorder = Recorder()
        await #expect(throws: AssistantCloudError.self) {
            _ = try await driver(recorder: recorder, consent: { _ in
                throw AssistantCloudError.consentRequired(.openAI)
            }).run(conversation: conversation(), provider: .openAI)
        }
        #expect(recorder.streamAttempts == 0)
    }

    @Test("retry classification")
    func classification() {
        #expect(CloudRetryPolicy.isRetryable(AssistantCloudError.http(429, nil)))
        #expect(CloudRetryPolicy.isRetryable(AssistantCloudError.http(500, nil)))
        #expect(CloudRetryPolicy.isRetryable(AssistantCloudError.http(599, nil)))
        #expect(CloudRetryPolicy.isRetryable(AssistantCloudError.interrupted))
        #expect(CloudRetryPolicy.isRetryable(URLError(.notConnectedToInternet)))
        #expect(!CloudRetryPolicy.isRetryable(AssistantCloudError.http(401, nil)))
        #expect(!CloudRetryPolicy.isRetryable(AssistantCloudError.http(400, nil)))
        #expect(!CloudRetryPolicy.isRetryable(AssistantCloudError.provider(code: "x", message: "y")))
        #expect(!CloudRetryPolicy.isRetryable(CancellationError()))
        #expect(CloudRetryPolicy().delay(attempt: 1) == .seconds(1))
        #expect(CloudRetryPolicy().delay(attempt: 2) == .seconds(2))
        #expect(CloudRetryPolicy().delay(attempt: 3) == .seconds(4))
    }
}

// MARK: - Registry: plan → review → commit, typed errors

@Suite("Assistant tool registry") @MainActor
struct AssistantToolRegistryTests {
    private final class FakeCore: @unchecked Sendable {
        var requests: [AgentToolCallRequest] = []
        var handler: (AgentToolCallRequest) throws -> AgentToolCallResponse = { _ in
            throw AgentToolError.unavailable
        }
    }

    private func makeRegistry(
        tier: AgentToolTier = .write, fake: FakeCore, proposal: ToolProposal? = nil
    ) throws -> AssistantToolRegistry {
        let registry = AssistantToolRegistry(toolbox: testToolbox([.collection]), tier: tier)
        registry.manifest = try fixtureManifest()
        registry.reviewProposal = { _ in proposal != nil }
        registry.reviewCoordinator = ReviewSessionCoordinator()
        return registry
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
        } operation: {
            try await operation()
        }
    }

    @Test("read tools run immediately through the core")
    func readRuns() async throws {
        let fake = FakeCore()
        fake.handler = { request in
            #expect(request.tool == "deck_tree" && request.commit == false)
            return AgentToolCallResponse(
                status: .ok, tool: "deck_tree",
                structured: ["decks": []], text: "3 decks"
            )
        }
        let registry = try makeRegistry(fake: fake)
        try await withFake(fake) {
            let outcome = await registry.run(CloudToolCall(id: "1", name: "deck_tree", arguments: "{}"))
            #expect(outcome.kind == .ok)
            #expect(outcome.structured?["decks"]?.array == [])
            #expect(fake.requests.count == 1)
        }
    }

    @Test("write tools plan, wait for review, then commit with the plan token")
    func writePlanCommit() async throws {
        let fake = FakeCore()
        fake.handler = { request in
            if request.commit {
                #expect(request.planToken == "tok-1")
                return AgentToolCallResponse(
                    status: .committed, tool: request.tool,
                    structured: ["deck_id": 42], text: "created deck 'X'"
                )
            }
            return AgentToolCallResponse(
                status: .proposed, tool: request.tool, planToken: "tok-1",
                structured: ["name": "X"], text: "will create deck 'X'"
            )
        }
        let registry = try makeRegistry(fake: fake, proposal: ToolProposal(
            tool: "create_deck", effect: .write, preview: "will create deck 'X'",
            structured: ["name": "X"], args: ["name": "X"], planToken: "tok-1"
        ))
        try await withFake(fake) {
            let outcome = await registry.run(CloudToolCall(id: "1", name: "create_deck", arguments: #"{"name":"X"}"#))
            #expect(outcome.kind == .committed)
            if case .number(let deckID)? = outcome.structured?["deck_id"] {
                #expect(deckID == 42)
            } else {
                Issue.record("expected a deck_id number")
            }
            #expect(fake.requests.count == 2)
            #expect(fake.requests[0].commit == false)
            #expect(fake.requests[1].commit == true && fake.requests[1].planToken == "tok-1")
        }
    }

    @Test("a declined proposal never commits")
    func declined() async throws {
        let fake = FakeCore()
        fake.handler = { request in
            AgentToolCallResponse(
                status: .proposed, tool: request.tool, planToken: "tok",
                structured: [:], text: "will rename"
            )
        }
        let registry = try makeRegistry(fake: fake, proposal: nil) // review answers no
        try await withFake(fake) {
            let outcome = await registry.run(CloudToolCall(id: "1", name: "rename_deck", arguments: #"{"deck":"A","new_name":"B"}"#))
            #expect(outcome.kind == .declined)
            #expect(fake.requests.count == 1) // plan only, no commit
            #expect(fake.requests[0].commit == false)
        }
    }

    @Test("a commit conflict surfaces as a typed failed outcome, not a silent pass")
    func conflict() async throws {
        let fake = FakeCore()
        fake.handler = { request in
            if request.commit { throw AgentToolError.conflict }
            return AgentToolCallResponse(
                status: .proposed, tool: request.tool, planToken: "tok",
                structured: [:], text: "will update"
            )
        }
        let registry = try makeRegistry(fake: fake, proposal: ToolProposal(
            tool: "update_note_fields", effect: .write, preview: "will update",
            structured: [:], args: ["note_id": 1, "fields": [:]], planToken: "tok"
        ))
        try await withFake(fake) {
            let outcome = await registry.run(CloudToolCall(
                id: "1", name: "update_note_fields",
                arguments: #"{"note_id":1,"fields":{"Front":"x"}}"#
            ))
            #expect(outcome.kind == .failed)
            #expect(outcome.error == .conflict)
            #expect(outcome.stepText.contains("changed"))
        }
    }

    @Test("destructive commits add confirm:true; destructive tools are hidden below the full tier")
    func destructive() async throws {
        let fake = FakeCore()
        fake.handler = { request in
            if request.commit {
                #expect(request.args["confirm"]?.bool == true)
                return AgentToolCallResponse(
                    status: .committed, tool: request.tool,
                    structured: [:], text: "deleted 2 notes", checkpoint: "backup in /b"
                )
            }
            return AgentToolCallResponse(
                status: .proposed, tool: request.tool, planToken: "tok",
                structured: [:], text: "will delete 2 notes"
            )
        }
        // At write tier the destructive tool is not even offered.
        let writeRegistry = try makeRegistry(tier: .write, fake: fake)
        #expect(!writeRegistry.specs.contains { $0.name == "delete_notes" })
        let fullRegistry = try makeRegistry(tier: .full, fake: fake, proposal: ToolProposal(
            tool: "delete_notes", effect: .destructive, preview: "will delete 2 notes",
            structured: [:], args: ["note_ids": [1, 2]], planToken: "tok"
        ))
        #expect(fullRegistry.specs.contains { $0.name == "delete_notes" })
        try await withFake(fake) {
            let outcome = await fullRegistry.run(CloudToolCall(
                id: "1", name: "delete_notes", arguments: #"{"note_ids":[1,2],"confirm":true}"#
            ))
            #expect(outcome.kind == .committed)
            #expect(outcome.text.contains("backup"))
            #expect(fake.requests.last?.args["confirm"]?.bool == true)
        }
    }

    @Test("unknown tools and malformed arguments return invalid_input without running anything")
    func invalidInput() async throws {
        let fake = FakeCore()
        let registry = try makeRegistry(fake: fake)
        try await withFake(fake) {
            let unknown = await registry.run(CloudToolCall(id: "1", name: "nope", arguments: "{}"))
            #expect(unknown.kind == .failed)
            if case .invalidInput(let field, _) = unknown.error { #expect(field == "tool") } else {
                Issue.record("expected invalid_input, got \(String(describing: unknown.error))")
            }

            let malformed = await registry.run(CloudToolCall(id: "2", name: "create_deck", arguments: "[1,2]"))
            #expect(malformed.kind == .failed)
            if case .invalidInput(let field, _) = malformed.error { #expect(field == "args") } else {
                Issue.record("expected invalid_input, got \(String(describing: malformed.error))")
            }
            #expect(fake.requests.isEmpty) // nothing ran
        }
    }
}
