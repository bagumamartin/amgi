#if os(macOS)
package import AmgiAppShared
package import AnkiKit
package import Foundation
package import MCP

/// Pure mapping between the tool core's manifest and the MCP wire types:
/// `tools/list` (filtered by the configured tier) and `tools/call`
/// results/errors. Kept free of sockets and actors so the tests can drive it
/// directly with a manifest fixture and injected closures.
package enum MCPToolSurface {
    /// The core capability tier the settings pane's `ToolTier` maps to.
    package static func agentTier(from settingsTier: ToolTier) -> AgentToolTier {
        switch settingsTier {
        case .readOnly: return .read
        case .safeWrite: return .write
        case .full: return .full
        }
    }

    /// `tools/list`: the manifest entries the tier allows, as MCP tools with
    /// their input/output schemas verbatim and effect annotations.
    package static func listTools(manifest: AgentToolManifest, tier: AgentToolTier) -> [MCP.Tool] {
        manifest.tools
            .filter { $0.tier <= tier }
            .map { entry in
                MCP.Tool(
                    name: entry.name,
                    description: entry.description,
                    inputSchema: (try? MCP.Value(entry.inputSchema)) ?? .null,
                    annotations: MCP.Tool.Annotations(
                        readOnlyHint: entry.effect == .read,
                        destructiveHint: entry.effect == .destructive ? true : nil,
                        idempotentHint: entry.effect == .read ? true : nil,
                        openWorldHint: true
                    ),
                    outputSchema: (try? MCP.Value(entry.outputSchema)) ?? nil
                )
            }
    }

    /// MCP `Value` → the bridge's JSON tree (arguments cross as raw JSON).
    package static func toolJSON(from arguments: [String: MCP.Value]?) -> ToolJSON {
        guard let arguments,
              let data = try? JSONEncoder().encode(arguments),
              let json = ToolJSON.parse(data)
        else { return .object([:]) }
        return json
    }

    /// `tools/call`. The tier is re-checked per call (a client can ask for a
    /// tool the list no longer shows); device-only tools go to the Swift
    /// adapter first; everything else runs through the shared plan/commit
    /// runner. Errors become `isError: true` results carrying the typed
    /// `AgentToolError` rendered — never string-matched.
    package static func callTool(
        name: String,
        arguments: ToolJSON,
        manifest: AgentToolManifest,
        tier: AgentToolTier,
        run: @Sendable (AgentToolManifestEntry, ToolJSON) async throws -> AgentToolRunResult,
        deviceTool: @Sendable (AgentToolManifestEntry) async throws -> AgentToolCallResponse?
    ) async throws -> MCP.CallTool.Result {
        guard let entry = manifest.entry(named: name) else {
            throw AgentToolError.invalidInput(field: "tool", reason: "there is no tool named \(name)")
        }
        guard entry.tier <= tier else {
            throw AgentToolError.denied(
                reason: "'\(name)' requires the \(entry.tier.rawValue) tier; the current tier is \(tier.rawValue)"
            )
        }
        // Non-portable entries are device-only by manifest contract. The
        // Swift adapter serves the ones it can (the live review context);
        // the rest fall through to the core, which serves them on device.
        if !entry.portable, let response = try await deviceTool(entry) {
            return try successResult(response)
        }
        let result = try await run(entry, arguments)
        if result.declined {
            throw AgentToolError.denied(reason: "the proposed change was not approved")
        }
        return try successResult(result.response)
    }

    /// A successful call: structuredContent plus a short text rendering.
    /// `view_media` also carries its files as content the client can
    /// perceive (image/audio blocks, other kinds as embedded resources),
    /// and drops the base64 from structuredContent so it isn't sent twice.
    package static func successResult(_ response: AgentToolCallResponse) throws -> MCP.CallTool.Result {
        var structured = response.structured
        var media: [MCP.Tool.Content] = []
        if response.tool == viewMediaTool, let files = response.structured["files"]?.array {
            media = files.compactMap(mediaContent)
            structured = .object(["files": .array(files.map(withoutData))])
        }
        return try MCP.CallTool.Result(
            content: [.text(
                text: response.text.isEmpty ? response.status.rawValue : response.text,
                annotations: nil,
                _meta: nil
            )] + media,
            structuredContent: try? MCP.Value(structured)
        )
    }

    package static let viewMediaTool = "view_media"

    /// Image types every MCP client renders; audio types clients take.
    private static let imageTypes: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp"]
    private static let audioTypes: Set<String> = ["audio/wav", "audio/mpeg"]

    static func mediaContent(_ file: ToolJSON) -> MCP.Tool.Content? {
        guard let base64 = file["data_base64"]?.string,
              let name = file["filename"]?.string,
              let mime = file["mime_type"]?.string else { return nil }
        if imageTypes.contains(mime) {
            return .image(data: base64, mimeType: mime, annotations: nil, _meta: nil)
        }
        if audioTypes.contains(mime) {
            return .audio(data: base64, mimeType: mime, annotations: nil, _meta: nil)
        }
        guard let data = Data(base64Encoded: base64) else { return nil }
        let uri = "ijuka-media:///" + (name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name)
        return .resource(resource: .binary(data, uri: uri, mimeType: mime))
    }

    private static func withoutData(_ file: ToolJSON) -> ToolJSON {
        guard var object = file.object else { return file }
        object["data_base64"] = nil
        return .object(object)
    }

    /// A failed call: `isError: true` with the typed error's message.
    package static func errorResult(_ error: any Error) -> MCP.CallTool.Result {
        let message: String
        if let toolError = error as? AgentToolError {
            message = toolError.errorDescription ?? error.localizedDescription
        } else if let localized = error as? any LocalizedError {
            message = localized.errorDescription ?? error.localizedDescription
        } else {
            message = error.localizedDescription
        }
        return MCP.CallTool.Result(
            content: [.text(text: message, annotations: nil, _meta: nil)],
            isError: true
        )
    }
}
#endif
