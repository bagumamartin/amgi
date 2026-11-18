import AnkiBackend
import AnkiProtoBridge
public import AnkiKit
public import Dependencies
import DependenciesMacros
import Foundation

/// The ijuka-tools core (service 201): list the tool manifest, call one tool
/// with plan/commit. Errors are decoded into the typed ``AgentToolError``
/// mirroring the Rust enum — the rc-1 JSON body rides on
/// `BackendError.rawBytes` and is decoded structurally, never string-matched.
@DependencyClient
public struct AgentToolsService: Sendable {
    /// The tool manifest (`{"tools": [...]}` from the core's `list` method).
    public var listManifest: @Sendable () throws -> AgentToolManifest
    /// Runs one tool call. Writes are two-phase: `commit: false` plans and
    /// returns a `plan_token`; `commit: true` with that token applies it.
    public var call: @Sendable (_ request: AgentToolCallRequest) throws -> AgentToolCallResponse
}

extension AgentToolsService: DependencyKey {
    public static let liveValue: Self = {
        @Dependency(\.ankiBackend) var backend
        return Self(
            listManifest: {
                do {
                    return try backend.invoke(.toolsManifest())
                } catch {
                    throw Self.mapError(error)
                }
            },
            call: { request in
                do {
                    return try backend.invoke(.callAgentTool(request))
                } catch {
                    throw Self.mapError(error)
                }
            }
        )
    }()

    /// Maps an FFI failure to the typed tool error. The tools service
    /// answers rc 1 with `{"error": {"kind": …}}`; when those bytes are
    /// present they decode into `AgentToolError`, otherwise the
    /// `BackendError` passes through (e.g. the collection is closed).
    static func mapError(_ error: any Error) -> any Error {
        guard let backendError = error as? BackendError,
              let raw = backendError.rawBytes,
              let envelope = try? JSONDecoder().decode(AgentToolErrorEnvelope.self, from: raw)
        else { return error }
        return envelope.error
    }
}

extension AgentToolsService: TestDependencyKey {
    public static let testValue = AgentToolsService()
}

extension DependencyValues {
    public var agentToolsService: AgentToolsService {
        get { self[AgentToolsService.self] }
        set { self[AgentToolsService.self] = newValue }
    }
}
