import AmgiAppShared
import AnkiKit
import Foundation
import MCP
import Testing
@testable import MCPFeature

private func protocolFixtureManifest() throws -> AgentToolManifest {
    let url = try #require(Bundle.module.url(forResource: "tool-manifest-fixture", withExtension: "json"))
    return try JSONDecoder().decode(AgentToolManifest.self, from: Data(contentsOf: url))
}

/// Drives the real MCP protocol (SDK client ↔ the server built by
/// MCPAgentServer.makeServer) over an in-memory transport: initialize,
/// tools/list filtered by tier, a tools/call round trip with structuredContent,
/// an isError call, and a tools/list_changed notification after a tier change.
@Suite("MCP server over the wire (in-memory transport)")
struct MCPServerProtocolTests {
    @Test("initialize, tools/list, tools/call and list_changed")
    func protocolRoundTrip() async throws {
        let manifest = try protocolFixtureManifest()
        let tierBox = TierBox(tier: .read)

        let (clientTransport, serverTransport) = await MCP.InMemoryTransport.createConnectedPair()
        let client = MCP.Client(name: "test-client", version: "1.0")
        let server = await MCPAgentServer.makeServer(
            toolsList: { MCPToolSurface.listTools(manifest: manifest, tier: tierBox.tier) },
            callTool: { params in
                do {
                    return try await MCPToolSurface.callTool(
                        name: params.name,
                        arguments: MCPToolSurface.toolJSON(from: params.arguments),
                        manifest: manifest,
                        tier: tierBox.tier,
                        run: { entry, args in
                            AgentToolRunResult(response: AgentToolCallResponse(
                                status: .ok, tool: entry.name,
                                structured: ["echo": args], text: "ran \(entry.name)"
                            ))
                        },
                        deviceTool: { _ in nil }
                    )
                } catch {
                    return MCPToolSurface.errorResult(error)
                }
            }
        )

        let box = NotificationBox()
        await client.onNotification(MCP.ToolListChangedNotification.self) { message in
            await box.add(message.method)
        }

        try await server.start(transport: serverTransport)
        let initResult = try await client.connect(transport: clientTransport)
        #expect(initResult.serverInfo.name == "ijuka")
        #expect(initResult.capabilities.tools?.listChanged == true)

        // tools/list at the read tier: only read-tier tools.
        let readTools = try await client.listTools()
        #expect(readTools.tools.count == manifest.tools.filter { $0.tier == .read }.count)
        #expect(readTools.tools.contains { $0.name == "deck_tree" })
        #expect(!readTools.tools.contains { $0.name == "delete_deck" })

        // A read tools/call round trip: structuredContent + text, no isError.
        let request = MCP.CallTool.request(MCP.CallTool.Parameters(
            name: "deck_tree", arguments: ["limit": 3]
        ))
        let context = try await client.send(request)
        let result = try await context.value
        #expect(result.isError != true)
        #expect(result.structuredContent?.objectValue?["echo"]?.objectValue?["limit"]?.intValue == 3)
        #expect(result.content == [.text(text: "ran deck_tree", annotations: nil, _meta: nil)])

        // An unknown tool is an isError result, not a protocol error.
        let unknown = try await client.callTool(name: "nope", arguments: [:])
        #expect(unknown.isError == true)
        #expect(unknown.content.first == .text(
            text: "Invalid input for tool: there is no tool named nope",
            annotations: nil, _meta: nil
        ))

        // Tier change: the list grows and clients get list_changed.
        tierBox.tier = .full
        let fullTools = try await client.listTools()
        #expect(fullTools.tools.count == manifest.tools.count)
        try await server.notify(MCP.Message<MCP.ToolListChangedNotification>(
            method: MCP.ToolListChangedNotification.name,
            params: MCP.Empty()
        ))
        try await Task.sleep(for: .milliseconds(300))
        let notifications = await box.values
        #expect(notifications.contains("notifications/tools/list_changed"))

        await client.disconnect()
        await server.stop()
    }

    /// Clients that pipeline tools/list right behind initialize (without
    /// waiting for its response) must still get an answer. Under the SDK's
    /// strict mode the request raced the initialize handler and was dropped
    /// without any response.
    @Test("tools/list sent right behind initialize still gets a response")
    func pipelinedListAfterInitialize() async throws {
        let manifest = try protocolFixtureManifest()
        let (clientTransport, serverTransport) = await MCP.InMemoryTransport.createConnectedPair()
        let server = await MCPAgentServer.makeServer(
            toolsList: { MCPToolSurface.listTools(manifest: manifest, tier: .read) },
            callTool: { _ in MCP.CallTool.Result(content: []) }
        )
        try await server.start(transport: serverTransport)
        try await clientTransport.connect()

        let lines = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}"#,
        ]
        for line in lines {
            try await clientTransport.send(Data(line.utf8))
        }

        var answered: Set<Int> = []
        let stream = await clientTransport.receive()
        let reader = Task {
            for try await data in stream {
                let object = try JSONDecoder().decode([String: MCP.Value].self, from: data)
                if let id = object["id"]?.intValue, object["result"] != nil {
                    answered.insert(id)
                }
                if answered.isSuperset(of: [1, 2]) { break }
            }
            return answered
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(5))
            reader.cancel()
        }
        let result = try await reader.value
        timeout.cancel()
        #expect(result == [1, 2])

        await server.stop()
    }
}

/// Mutable tier holder (a captured var cannot cross @Sendable closures).
private final class TierBox: @unchecked Sendable {
    var tier: AgentToolTier
    init(tier: AgentToolTier) { self.tier = tier }
}

/// Collects notification methods without a lock (NSLock is unavailable in
/// async contexts under strict memory safety).
private actor NotificationBox {
    private(set) var values: [String] = []
    func add(_ value: String) { values.append(value) }
}
