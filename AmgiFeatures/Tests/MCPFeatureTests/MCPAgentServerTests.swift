import AnkiKit
import Foundation
import Testing
@testable import MCPFeature

@Suite("MCP agent server: settings and idle quit")
struct MCPAgentServerTests {
    @Test("a missing mcp.json means defaults; a malformed one fails closed")
    func loadSettings() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcp-server-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("mcp.json").path

        // Missing file → defaults (enabled, safeWrite tier).
        let missing = MCPAgentServer.loadSettings(at: path)
        #expect(missing?.enabled == true)
        #expect(missing?.tier == .safeWrite)

        // Well-formed file → its values.
        try Data(#"{"enabled":true,"tier":"full","blockWritesWhileAppRunning":false,"snapshotsBeforeDestructive":true}"#.utf8)
            .write(to: URL(fileURLWithPath: path))
        let loaded = MCPAgentServer.loadSettings(at: path)
        #expect(loaded?.tier == .full)

        // Malformed file → nil (fail closed), not defaults.
        try Data("{ not json".utf8).write(to: URL(fileURLWithPath: path))
        #expect(MCPAgentServer.loadSettings(at: path) == nil)
    }

    @Test("the idle-quit rule fires only after the timeout without a call")
    func idleQuitRule() {
        let start = Date(timeIntervalSince1970: 1_000)
        #expect(MCPAgentServer.shouldQuit(lastActivity: start, now: start) == false)
        #expect(MCPAgentServer.shouldQuit(lastActivity: start, now: start.addingTimeInterval(599)) == false)
        #expect(MCPAgentServer.shouldQuit(lastActivity: start, now: start.addingTimeInterval(600)) == true)
        #expect(MCPAgentServer.shouldQuit(lastActivity: start, now: start.addingTimeInterval(3600)) == true)
        // A call resets the clock.
        let afterCall = start.addingTimeInterval(599)
        #expect(MCPAgentServer.shouldQuit(lastActivity: afterCall, now: afterCall.addingTimeInterval(599)) == false)
    }

    @Test("the app never idle-quits while a client is connected")
    func idleQuitWaitsForClients() {
        let start = Date(timeIntervalSince1970: 1_000)
        let late = start.addingTimeInterval(3600)
        #expect(MCPAgentServer.shouldQuit(lastActivity: start, openConnections: 1, now: late) == false)
        #expect(MCPAgentServer.shouldQuit(lastActivity: start, openConnections: 0, now: late) == true)
    }
}
