import AnkiBackend
import AnkiKit
import AnkiServices
import Dependencies
import Foundation
import Testing
@testable import AnkiServices

// MARK: - Fixture decoding (no engine needed)

@Suite("AgentToolsService decoding")
struct AgentToolsServiceDecodeTests {
    private var fixtureManifest: AgentToolManifest {
        let url = Bundle.module.url(forResource: "tool-manifest-fixture", withExtension: "json")!
        return try! JSONDecoder().decode(AgentToolManifest.self, from: Data(contentsOf: url))
    }

    @Test("fixture manifest decodes into typed entries")
    func manifestDecoding() {
        let manifest = fixtureManifest
        #expect(manifest.tools.count == 31)
        for entry in manifest.tools {
            #expect(!entry.name.isEmpty)
            #expect(!entry.description.isEmpty)
            #expect(entry.inputSchema["type"]?.string == "object")
            #expect(entry.outputSchema.object != nil)
            #expect(entry.effect == .read || entry.effect == .write || entry.effect == .destructive)
            #expect(entry.tier == .read || entry.tier == .write || entry.tier == .full)
        }
        // tier is the effect's minimum
        #expect(manifest.entry(named: "deck_tree")?.tier == .read)
        #expect(manifest.entry(named: "create_deck")?.effect == .write)
        #expect(manifest.entry(named: "create_deck")?.tier == .write)
        #expect(manifest.entry(named: "delete_notes")?.effect == .destructive)
        #expect(manifest.entry(named: "delete_notes")?.tier == .full)
        #expect(manifest.entry(named: "add_note")?.inputSchema["properties"]?["fields"]?["type"]?.string == "object")
    }

    @Test("call request encodes with the wire's snake_case keys")
    func callRequestEncoding() throws {
        let request = AgentToolCallRequest(
            tool: "create_deck", args: ["name": "X"], tier: .write,
            commit: true, planToken: "tok", backupDir: "/tmp/b"
        )
        let json = try JSONDecoder().decode(ToolJSON.self, from: JSONEncoder().encode(request))
        #expect(json["tool"]?.string == "create_deck")
        #expect(json["args"]?["name"]?.string == "X")
        #expect(json["tier"]?.string == "write")
        #expect(json["commit"]?.bool == true)
        #expect(json["plan_token"]?.string == "tok")
        #expect(json["backup_dir"]?.string == "/tmp/b")
    }

    @Test("call request decodes with defaults for optional fields")
    func callRequestDecoding() throws {
        let request = try JSONDecoder().decode(
            AgentToolCallRequest.self,
            from: Data(#"{"tool":"deck_tree","args":{},"tier":"read"}"#.utf8)
        )
        #expect(request.commit == false && request.planToken == nil && request.backupDir == nil)
        #expect(request.tier == .read)
    }

    @Test("call responses decode for every status")
    func callResponseDecoding() throws {
        let ok = try JSONDecoder().decode(
            AgentToolCallResponse.self,
            from: Data(#"{"status":"ok","tool":"deck_tree","structured":{"decks":[]},"text":"3 decks"}"#.utf8)
        )
        #expect(ok.status == .ok && ok.planToken == nil && ok.text == "3 decks")
        #expect(ok.structured["decks"]?.array == [])

        let proposed = try JSONDecoder().decode(
            AgentToolCallResponse.self,
            from: Data(#"{"status":"proposed","tool":"create_deck","plan_token":"t1","structured":{},"text":"will create deck 'X'"}"#.utf8)
        )
        #expect(proposed.status == .proposed && proposed.planToken == "t1")

        let committed = try JSONDecoder().decode(
            AgentToolCallResponse.self,
            from: Data(#"{"status":"committed","tool":"delete_notes","structured":{},"text":"deleted 2","checkpoint":"backup in /b"}"#.utf8)
        )
        #expect(committed.status == .committed && committed.checkpoint == "backup in /b")
    }

    @Test("error envelope decodes into the typed enum, every kind")
    func errorDecoding() throws {
        func decode(_ json: String) throws -> AgentToolError {
            let envelope = try JSONDecoder().decode(AgentToolErrorEnvelope.self, from: Data(json.utf8))
            return envelope.error
        }
        #expect(try decode(#"{"error":{"kind":"not_found"}}"#) == .notFound)
        #expect(try decode(#"{"error":{"kind":"invalid_input","field":"flag","reason":"must be 0-7"}}"#)
            == .invalidInput(field: "flag", reason: "must be 0-7"))
        #expect(try decode(#"{"error":{"kind":"denied","reason":"tier too low"}}"#) == .denied(reason: "tier too low"))
        #expect(try decode(#"{"error":{"kind":"conflict"}}"#) == .conflict)
        #expect(try decode(#"{"error":{"kind":"unavailable"}}"#) == .unavailable)
        #expect(try decode(#"{"error":{"kind":"engine","code":"db_error","message":"locked"}}"#)
            == .engine(code: "db_error", message: "locked"))
    }

    @Test("BackendError keeps the raw rc-1 body for typed decoding")
    func backendErrorRawBytes() {
        let body = Data(#"{"error":{"kind":"conflict"}}"#.utf8)
        let error = BackendError(errorBytes: body)
        #expect(error.rawBytes == body)
        let envelope = try? JSONDecoder().decode(AgentToolErrorEnvelope.self, from: error.rawBytes ?? Data())
        #expect(envelope?.error == .conflict)
        // A protobuf envelope still decodes as before and carries its bytes too.
        let proto = BackendError(kind: .notFoundError, message: "x")
        #expect(proto.rawBytes == nil && proto.kind == .notFoundError)
    }

    @Test("service maps a tools-service rc-1 body to the typed error")
    func serviceMapsTypedError() {
        let unavailable = AgentToolsService.mapError(
            BackendError(errorBytes: Data(#"{"error":{"kind":"unavailable"}}"#.utf8))
        )
        #expect(unavailable as? AgentToolError == .unavailable)
        let denied = AgentToolsService.mapError(
            BackendError(errorBytes: Data(#"{"error":{"kind":"denied","reason":"no"}}"#.utf8))
        )
        #expect(denied as? AgentToolError == .denied(reason: "no"))
        // A non-tools error (e.g. protobuf envelope) passes through untouched.
        let other = BackendError(kind: .notFoundError, message: "nope")
        let mapped = AgentToolsService.mapError(other)
        #expect((mapped as? BackendError)?.kind == .notFoundError)
    }}

// MARK: - Live engine tests — NEED the rebuilt AnkiRustLib.xcframework
//
// The shipped framework predates service 201 (ijuka-tools, commit 2e6c0b1b);
// these tests fail against it with a plain BackendError and pass once the
// xcframework is rebuilt with the tools service.

@Suite("AgentToolsService live (requires xcframework with service 201)")
struct AgentToolsServiceLiveTests {
    private func withBackend(
        _ operation: (AnkiBackend) async throws -> Void
    ) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agent-tools-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let backend = try AnkiBackend()
        try backend.openCollection(
            collectionPath: directory.appendingPathComponent("collection.anki2").path,
            mediaFolderPath: directory.appendingPathComponent("media").path,
            mediaDbPath: directory.appendingPathComponent("media.db").path
        )
        defer { try? backend.closeCollection() }
        try await withDependencies {
            $0.ankiBackend = backend
            $0.agentToolsService = .liveValue
        } operation: {
            try await operation(backend)
        }
    }

    @Test("list returns the manifest over the FFI")
    func listManifestLive() async throws {
        try await withBackend { _ in
            @Dependency(\.agentToolsService) var tools
            let manifest = try await backendOffload { try tools.listManifest() }
            #expect(manifest.tools.count == 31)
            #expect(manifest.entry(named: "deck_tree")?.effect == .read)
            #expect(manifest.entry(named: "delete_notes")?.tier == .full)
        }
    }

    @Test("read tool runs; write plans and commits; read tier is denied; unknown tool is invalid_input")
    func callLive() async throws {
        try await withBackend { _ in
            @Dependency(\.agentToolsService) var tools

            let tree = try await backendOffload {
                try tools.call(.init(tool: "deck_tree", tier: .read))
            }
            #expect(tree.status == .ok && tree.structured["decks"]?.array != nil)

            // write at read tier → denied
            do {
                _ = try await backendOffload {
                    try tools.call(.init(tool: "create_deck", args: ["name": "Live Deck"], tier: .read))
                }
                Issue.record("expected a typed denial")
            } catch let error as AgentToolError {
                if case .denied = error {} else {
                    Issue.record("expected denied, got \(error)")
                }
            }

            // plan → proposed with token
            let plan = try await backendOffload {
                try tools.call(.init(tool: "create_deck", args: ["name": "Live Deck"], tier: .write))
            }
            #expect(plan.status == .proposed)
            let token = try #require(plan.planToken)

            // commit without token → invalid_input on plan_token
            await #expect(throws: AgentToolError.self) {
                try await backendOffload {
                    try tools.call(.init(tool: "create_deck", args: ["name": "Live Deck"], tier: .write, commit: true))
                }
            }

            // commit with token → committed
            let committed = try await backendOffload {
                try tools.call(.init(
                    tool: "create_deck", args: ["name": "Live Deck"], tier: .write,
                    commit: true, planToken: token
                ))
            }
            #expect(committed.status == .committed)
            #expect(committed.structured["deck_id"]?.int != nil)

            // unknown tool → invalid_input on tool
            do {
                _ = try await backendOffload { try tools.call(.init(tool: "nope", tier: .read)) }
                Issue.record("expected a typed error")
            } catch let error as AgentToolError {
                if case .invalidInput(let field, _) = error { #expect(field == "tool") } else {
                    Issue.record("expected invalid_input, got \(error)")
                }
            }
        }
    }

    @Test("destructive commit without confirm is invalid_input")
    func destructiveConfirmLive() async throws {
        try await withBackend { _ in
            @Dependency(\.agentToolsService) var tools
            // The policy check runs before planning or any lookup, so no real
            // note or plan token is needed to reach it.
            let token = "unused"
            do {
                _ = try await backendOffload {
                    try tools.call(.init(
                        tool: "delete_notes", args: ["note_ids": [1]], tier: .full,
                        commit: true, planToken: token
                    ))
                }
                Issue.record("expected invalid_input for missing confirm")
            } catch let error as AgentToolError {
                if case .invalidInput(let field, _) = error { #expect(field == "confirm") } else {
                    Issue.record("expected invalid_input, got \(error)")
                }
            }
        }
    }
}
