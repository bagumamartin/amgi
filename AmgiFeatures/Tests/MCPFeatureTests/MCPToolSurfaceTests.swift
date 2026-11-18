import AmgiAppShared
import AnkiKit
import Foundation
import MCP
import Testing
@testable import MCPFeature

// MARK: - Fixture

private func fixtureManifest() throws -> AgentToolManifest {
    let url = try #require(Bundle.module.url(forResource: "tool-manifest-fixture", withExtension: "json"))
    return try JSONDecoder().decode(AgentToolManifest.self, from: Data(contentsOf: url))
}

// MARK: - tools/list

@Suite("MCP tool surface: tools/list")
struct MCPToolListTests {
    @Test("the settings tier maps to the core tier")
    func tierMapping() {
        #expect(MCPToolSurface.agentTier(from: .readOnly) == .read)
        #expect(MCPToolSurface.agentTier(from: .safeWrite) == .write)
        #expect(MCPToolSurface.agentTier(from: .full) == .full)
    }

    @Test("tools/list is the manifest filtered by tier, schemas verbatim, annotations by effect")
    func listFilteredByTier() throws {
        let manifest = try fixtureManifest()

        let readOnly = MCPToolSurface.listTools(manifest: manifest, tier: .read)
        #expect(readOnly.count == manifest.tools.filter { $0.tier == .read }.count)
        #expect(readOnly.allSatisfy { $0.annotations.readOnlyHint == true })
        #expect(!readOnly.contains { $0.name == "create_deck" })

        let full = MCPToolSurface.listTools(manifest: manifest, tier: .full)
        #expect(full.count == manifest.tools.count)

        let deckTree = try #require(full.first { $0.name == "deck_tree" })
        let entry = try #require(manifest.entry(named: "deck_tree"))
        let expectedInput = try MCP.Value(entry.inputSchema)
        let expectedOutput = try MCP.Value(entry.outputSchema)
        #expect(deckTree.inputSchema == expectedInput)
        #expect(deckTree.outputSchema == expectedOutput)
        #expect(deckTree.description == entry.description)

        let deleteDeck = try #require(full.first { $0.name == "delete_deck" })
        #expect(deleteDeck.annotations.destructiveHint == true)
        #expect(deleteDeck.annotations.readOnlyHint != true)
    }

    @Test("arguments cross from MCP values to the bridge JSON tree")
    func argumentsConversion() {
        let values: [String: MCP.Value] = [
            "n": 42, "s": "x", "b": true, "arr": [.string("a"), .int(1)],
            "obj": ["k": .null],
        ]
        let json = MCPToolSurface.toolJSON(from: values)
        #expect(json["n"]?.int == 42)
        #expect(json["s"]?.string == "x")
        #expect(json["b"]?.bool == true)
        #expect(json["arr"]?.array == [.string("a"), .number(1)])
        #expect(json["obj"]?.object?["k"] == .null)
        #expect(MCPToolSurface.toolJSON(from: nil) == .object([:]))
    }
}

// MARK: - tools/call

@Suite("MCP tool surface: tools/call")
struct MCPToolCallTests {
    @Test("a successful call maps to structuredContent plus a short text, no isError")
    func callSuccess() async throws {
        let manifest = try fixtureManifest()
        let result = try await MCPToolSurface.callTool(
            name: "deck_tree",
            arguments: .object([:]),
            manifest: manifest,
            tier: .full,
            run: { entry, _ in
                #expect(entry.name == "deck_tree")
                return AgentToolRunResult(response: AgentToolCallResponse(
                    status: .ok, tool: "deck_tree",
                    structured: ["decks": .array([])], text: "3 decks"
                ))
            },
            deviceTool: { _ in nil }
        )
        #expect(result.isError != true)
        #expect(result.structuredContent?.objectValue?["decks"]?.arrayValue == [])
        #expect(result.content == [.text(text: "3 decks", annotations: nil, _meta: nil)])
    }

    @Test("an unknown tool throws invalidInput, mapped to isError with the typed message")
    func unknownTool() async throws {
        let manifest = try fixtureManifest()
        await #expect(throws: AgentToolError.self) {
            try await MCPToolSurface.callTool(
                name: "nope", arguments: [:], manifest: manifest, tier: .full,
                run: { _, _ in throw AgentToolError.unavailable },
                deviceTool: { _ in nil }
            )
        }
        let rendered = MCPToolSurface.errorResult(AgentToolError.invalidInput(field: "tool", reason: "there is no tool named nope"))
        #expect(rendered.isError == true)
        #expect(rendered.content == [.text(
            text: "Invalid input for tool: there is no tool named nope",
            annotations: nil, _meta: nil
        )])
    }

    @Test("a tool above the configured tier is denied per call, even if listed earlier")
    func tierDenial() async throws {
        let manifest = try fixtureManifest()
        do {
            _ = try await MCPToolSurface.callTool(
                name: "delete_deck", arguments: ["deck": "X"],
                manifest: manifest, tier: .read,
                run: { _, _ in throw AgentToolError.unavailable },
                deviceTool: { _ in nil }
            )
            Issue.record("expected a denial")
        } catch let error as AgentToolError {
            guard case .denied(let reason) = error else {
                Issue.record("expected .denied, got \(error)")
                return
            }
            #expect(reason.contains("full"))
        }
    }

    @Test("non-portable tools go to the device adapter before the core")
    func deviceToolRouting() async throws {
        let manifest = try fixtureManifest()
        let result = try await MCPToolSurface.callTool(
            name: "get_review_context", arguments: [:],
            manifest: manifest, tier: .read,
            run: { _, _ in throw AgentToolError.unavailable },  // the core cannot serve it
            deviceTool: { entry in
                #expect(entry.name == "get_review_context")
                return AgentToolCallResponse(
                    status: .ok, tool: entry.name,
                    structured: ["scope": .string("All Decks")], text: "scope: All Decks"
                )
            }
        )
        #expect(result.isError != true)
        #expect(result.structuredContent?.objectValue?["scope"]?.stringValue == "All Decks")
    }

    @Test("a declined proposal surfaces as a typed denial")
    func declinedIsDenied() async throws {
        let manifest = try fixtureManifest()
        await #expect(throws: AgentToolError.self) {
            try await MCPToolSurface.callTool(
                name: "create_deck", arguments: ["name": "X"],
                manifest: manifest, tier: .write,
                run: { _, _ in AgentToolRunResult(
                    response: AgentToolCallResponse(status: .proposed, tool: "create_deck", planToken: "t", structured: [:], text: "plan"),
                    declined: true
                ) },
                deviceTool: { _ in nil }
            )
        }
    }

    @Test("engine errors render with isError and the typed message, never string-matched")
    func errorRendering() {
        let conflict = MCPToolSurface.errorResult(AgentToolError.conflict)
        #expect(conflict.isError == true)
        #expect(conflict.content == [.text(
            text: "The collection changed since this was planned.",
            annotations: nil, _meta: nil
        )])
        let engine = MCPToolSurface.errorResult(AgentToolError.engine(code: "io", message: "disk full"))
        #expect(engine.content == [.text(
            text: "Engine error (io): disk full",
            annotations: nil, _meta: nil
        )])
    }
}
