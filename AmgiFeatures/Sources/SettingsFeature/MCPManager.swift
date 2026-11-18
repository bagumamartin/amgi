import AmgiAppCore
import AnkiKit
import Foundation
import Observation

/// App-side authority for MCP configuration. Owns `mcp.json` (in the app-group
/// container, read by the in-app MCP server) and renders the registration
/// snippets for external clients: the stdio helper bundled inside the app at
/// a stable path, with copyable one-liners per client. The app is sandboxed,
/// so it never writes other apps' config files — copy buttons only.
@MainActor
@Observable
final class MCPManager {
    static let shared = MCPManager()

    private(set) var settings: MCPSettings

    init() {
        settings = MCPSettings.load(from: Self.configURL.path)
    }

    static var configURL: URL {
        CollectionLayout.rootDirectory().appendingPathComponent("mcp.json")
    }

    func update(_ mutate: (inout MCPSettings) -> Void) {
        mutate(&settings)
        persist()
    }

    private func persist() {
        let url = Self.configURL
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(settings).write(to: url, options: .atomic)
            // The in-app MCP server observes this to broadcast
            // notifications/tools/list_changed (tier/master switch changed).
            NotificationCenter.default.post(name: .amgiMCPSettingsChanged, object: nil)
        } catch {
            NSLog("MCPManager: failed to write \(url.path): \(error)")
        }
    }

    // MARK: - Bundled helper

    /// The stdio helper shipped inside the app bundle — a stable path, so
    /// clients register it once and it survives app updates.
    var helperPath: String {
        Bundle.main.bundleURL
            .appendingPathComponent("Contents/MacOS/ijuka-mcp")
            .path
    }

    // MARK: - Registration snippets

    struct ConnectionSnippet: Identifiable {
        let label: String
        let text: String
        var id: String { label }
    }

    /// Copyable setup per client. Every snippet uses the bundled helper path.
    var connectionSnippets: [ConnectionSnippet] {
        let path = helperPath
        return [
            .init(
                label: "Claude Code",
                text: #"claude mcp add ijuka -- "\#(path)""#
            ),
            .init(
                label: "Cursor",
                text: """
                {
                  "mcpServers": {
                    "ijuka": {
                      "command": "\(path)"
                    }
                  }
                }
                """
            ),
            .init(
                label: "Codex",
                text: """
                {
                  "mcp_servers": {
                    "ijuka": {
                      "command": "\(path)"
                    }
                  }
                }
                """
            ),
        ]
    }
}
