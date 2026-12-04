import AmgiAppCore
import AnkiKit
import Foundation

/// What one assistant tool call actually did — the typed replacement for the
/// old SAVED / OPENED / FAILED / DECLINED string prefixes. The chat's
/// activity lines are generated from this, and the model receives the
/// structured JSON (`modelPayload`), so a reply can't claim a save that
/// didn't happen.
struct AssistantToolOutcome: Sendable, Equatable {
    enum Kind: String, Sendable, Codable {
        /// A read finished.
        case ok
        /// A write was planned; not applied (internal — resolved before the model sees it).
        case proposed
        /// A write/destructive change was applied after review.
        case committed
        /// The user declined the proposal; nothing was saved.
        case declined
        /// The call failed; `error` carries the typed reason.
        case failed
    }

    var kind: Kind
    var tool: String
    var text: String
    var structured: JSONValue?
    var error: AgentToolError?
    var icon: String
    /// Images the model should see. A tool result is text in every wire
    /// format, so these ride on a message right after the round's results.
    var images: [AssistantAttachment] = []

    init(
        kind: Kind, tool: String, text: String = "",
        structured: JSONValue? = nil, error: AgentToolError? = nil, icon: String = "wrench.and.screwdriver",
        images: [AssistantAttachment] = []
    ) {
        self.kind = kind
        self.tool = tool
        self.text = text
        self.structured = structured
        self.error = error
        self.icon = icon
        self.images = images
    }

    /// The JSON payload sent to the model as the tool result: the typed
    /// status plus the core's structured output.
    var modelPayload: String {
        var payload: [String: JSONValue] = [
            "status": .string(kind.rawValue),
            "tool": .string(tool),
            "text": .string(text),
            "structured": structured ?? .null,
        ]
        if let error {
            payload["error"] = error.jsonValue
        }
        return JSONValue.object(payload).serialized
    }

    /// The chat activity line, generated from the typed outcome.
    var stepText: String {
        switch kind {
        case .ok, .committed, .proposed:
            return text.isEmpty ? tool : text
        case .declined:
            return text.isEmpty ? L10n.text("Declined — nothing was saved.") : text
        case .failed:
            return error?.errorDescription ?? (text.isEmpty ? L10n.text("Something went wrong.") : text)
        }
    }

    var stepState: AssistantStep.State {
        switch kind {
        case .ok, .committed, .proposed: .done
        case .declined: .declined
        case .failed: .failed
        }
    }
}

extension AgentToolError {
    /// The error as a JSON value, for the model payload — same shape as the
    /// core's wire error, so the model sees one error format everywhere.
    var jsonValue: JSONValue {
        switch self {
        case .notFound: return ["kind": "not_found"]
        case .invalidInput(let field, let reason): return ["kind": "invalid_input", "field": .string(field), "reason": .string(reason)]
        case .denied(let reason): return ["kind": "denied", "reason": .string(reason)]
        case .conflict: return ["kind": "conflict"]
        case .unavailable: return ["kind": "unavailable"]
        case .engine(let code, let message): return ["kind": "engine", "code": .string(code), "message": .string(message)]
        }
    }
}

/// A proposed change from the core's plan phase, held for the user's review
/// before the commit call (which carries the plan token).
struct ToolProposal: Sendable, Identifiable, Equatable {
    let id = UUID()
    let tool: String
    let effect: AgentToolEffect
    /// The core's human-readable preview of the change.
    let preview: String
    let structured: ToolJSON
    let args: ToolJSON
    let planToken: String

    var destructive: Bool { effect == .destructive }
}

/// One tool the assistant can call: either an entry of the core's manifest
/// (run through the tools service) or a device-only tool implemented in
/// Swift. Both adapters (cloud JSON schema, FoundationModels `Tool`) are
/// generated from this one spec, so the two lists cannot drift.
struct AssistantToolSpec: Sendable, Identifiable {
    enum Source: Sendable, Equatable {
        case manifest
        case device
    }

    let name: String
    let description: String
    let inputSchema: ToolJSON
    let effect: AgentToolEffect
    let source: Source
    /// Runs the tool. Manifest tools go through the tools service (plan →
    /// review → commit for writes); device tools run in Swift.
    let run: @MainActor @Sendable (ToolJSON) async -> AssistantToolOutcome

    var id: String { name }

    init(
        name: String, description: String, inputSchema: ToolJSON, effect: AgentToolEffect,
        source: Source, run: @escaping @MainActor @Sendable (ToolJSON) async -> AssistantToolOutcome
    ) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
        self.effect = effect
        self.source = source
        self.run = run
    }

    /// A spec for a manifest entry (tests and adapters build these without a
    /// live core; `run` defaults to an unavailable outcome).
    init(
        manifestEntry entry: AgentToolManifestEntry,
        run: @escaping @MainActor @Sendable (ToolJSON) async -> AssistantToolOutcome = { _ in
            .init(kind: .failed, tool: "unavailable", error: .unavailable)
        }
    ) {
        self.init(
            name: entry.name, description: entry.description, inputSchema: entry.inputSchema,
            effect: entry.effect, source: .manifest, run: run
        )
    }
}
