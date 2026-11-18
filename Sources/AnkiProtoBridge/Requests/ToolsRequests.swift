import Foundation
public import AnkiBackend
public import AnkiKit

// MARK: - tools service (anki-bridge-rs ijuka-tools, service 201)

/// The ijuka-tools core over `anki_run_method`: method 0 `list` returns the
/// tool manifest, method 1 `call` runs one tool (plan/commit for writes).
/// JSON on both sides — see `tools_service.rs` in anki-bridge-rs. The
/// engine's protobuf error envelope does NOT apply: rc 1 bodies are
/// `{"error": {"kind": …}}`, which `AgentToolsService` decodes into the typed
/// `AgentToolError` via `BackendError.rawBytes`.
extension Request where Response == AgentToolManifest {
    /// The tool manifest: every tool's name, description, input/output
    /// schemas, effect, portability and minimum tier.
    public static func toolsManifest() -> Self {
        .init(
            serviceId: ServiceID.tools,
            methodId: ToolsMethod.list,
            encode: { Data() },
            decode: { bytes in
                try JSONDecoder().decode(AgentToolManifest.self, from: bytes)
            }
        )
    }
}

extension Request where Response == AgentToolCallResponse {
    /// Calls one tool. `commit: false` on a write/destructive tool returns a
    /// `proposed` response with a `plan_token`; the same call with
    /// `commit: true` and that token applies the change.
    public static func callAgentTool(_ request: AgentToolCallRequest) -> Self {
        .init(
            serviceId: ServiceID.tools,
            methodId: ToolsMethod.call,
            encode: { try JSONEncoder().encode(request) },
            decode: { bytes in
                try JSONDecoder().decode(AgentToolCallResponse.self, from: bytes)
            }
        )
    }
}
