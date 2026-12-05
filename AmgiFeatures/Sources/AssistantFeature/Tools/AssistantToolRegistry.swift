import AmgiAppCore
import AmgiAppShared
import AmgiReviewCore
import AnkiKit
import Foundation
import FoundationModels

/// The assistant's tool surface: the core's manifest (fetched over the tools
/// service, filtered by the assistant's tier) plus the device-only Swift
/// tools, merged into one spec list that both the cloud and the on-device
/// adapters are generated from. Tool calls to manifest tools go through the
/// shared runner in AmgiAppShared — reads run at once; writes plan, wait for
/// the user's review of the core's proposal, then commit with the plan token
/// (a conflict is reported, never silently retried); destructive tools
/// additionally require an explicit confirmation.
@MainActor
final class AssistantToolRegistry {
    private let toolbox: AssistantToolbox
    private let runner = AgentToolRunner()
    let tier: AgentToolTier

    /// The fetched manifest (set by `refreshManifest`; tests may inject a
    /// fixture directly).
    var manifest: AgentToolManifest?
    /// Set when the manifest could not be fetched (e.g. the engine predates
    /// service 201): only the device tools remain available.
    private(set) var manifestError: (any Error)?

    /// Inserts or replaces a step on the turn in progress.
    var report: (AssistantStep) -> Void = { _ in }
    /// Presents a core proposal (write/destructive) and resumes with the
    /// user's decision. Wired to the engine's review sheet.
    var reviewProposal: (ToolProposal) async -> Bool = { _ in false }
    /// Serializes commits with review sessions; tests use an isolated one.
    var reviewCoordinator: ReviewSessionCoordinator {
        get { runner.reviewCoordinator }
        set { runner.reviewCoordinator = newValue }
    }

    init(toolbox: AssistantToolbox, tier: AgentToolTier) {
        self.toolbox = toolbox
        self.tier = tier
    }

    /// Fetches the manifest once per registry. Failures leave the device
    /// tools working; the error is surfaced through `manifestError`.
    func refreshManifest() async {
        do {
            manifest = try await runner.listManifest()
            manifestError = nil
        } catch {
            manifestError = error
        }
    }

    /// All specs: manifest entries the tier allows, then the device tools.
    var specs: [AssistantToolSpec] {
        let fromManifest: [AssistantToolSpec] = (manifest?.tools ?? [])
            .filter { $0.tier <= tier }
            // view_media returns files as base64 JSON, which a chat model
            // reads as text; viewCardMedia hands them over as real media.
            .filter { $0.name != Self.viewMediaTool }
            .map { entry in
                AssistantToolSpec(
                    name: entry.name,
                    description: entry.description,
                    inputSchema: entry.inputSchema,
                    effect: entry.effect,
                    source: .manifest
                ) { [weak self] args in
                    await self?.runManifestTool(entry, args: args) ?? .init(
                        kind: .failed, tool: entry.name,
                        error: .unavailable
                    )
                }
            }
        return fromManifest + DeviceTools.specs(toolbox: toolbox)
    }

    // MARK: Adapters

    /// The cloud providers' function list, generated from the specs.
    func cloudTools() -> [CloudTool] {
        specs.map(ManifestAdapters.cloudTool)
    }

    /// The on-device model's routed subset (at most 6, from the attached
    /// context), as FoundationModels tools with runtime-built schemas.
    func foundationTools(for contexts: [AssistantContext]) -> [any Tool] {
        foundationSpecs(for: contexts).map { SpecFoundationTool(spec: $0) }
    }

    /// The routed subset itself, for prompts and tests.
    func foundationSpecs(for contexts: [AssistantContext]) -> [AssistantToolSpec] {
        ManifestAdapters.routeFoundationTools(specs, contexts: contexts)
    }

    // MARK: Running

    /// Runs one tool call from the model and returns the typed outcome. The
    /// model receives `outcome.modelPayload` (structured JSON); the chat's
    /// activity lines are reported from the outcome.
    func run(_ call: CloudToolCall) async -> AssistantToolOutcome {
        var args = ToolJSON.parse(call.arguments) ?? .null
        guard let spec = specs.first(where: { $0.name == call.name }) else {
            let outcome = AssistantToolOutcome(
                kind: .failed, tool: call.name,
                error: .invalidInput(field: "tool", reason: "there is no tool named \(call.name)")
            )
            report(AssistantStep(icon: outcome.icon, text: outcome.stepText, state: .failed))
            return outcome
        }
        // Malformed arguments: invalid_input back to the model, nothing runs.
        // Parameterless tools accept anything and get `{}`.
        if args.object == nil {
            if spec.inputSchema["properties"]?.object?.isEmpty ?? true {
                args = .object([:])
            } else {
                let outcome = AssistantToolOutcome(
                    kind: .failed, tool: call.name,
                    error: .invalidInput(field: "args", reason: "arguments must be a JSON object")
                )
                report(AssistantStep(icon: spec.icon, text: outcome.stepText, state: .failed))
                return outcome
            }
        }
        let outcome: AssistantToolOutcome
        if spec.source == .device {
            outcome = await spec.run(args)
        } else {
            outcome = await runManifestTool(spec, args: args)
        }
        if spec.source == .manifest {
            report(AssistantStep(icon: outcome.icon, text: outcome.stepText, state: outcome.stepState))
        }
        return outcome
    }

    /// A manifest tool's spec, reconstructed for running (the specs list
    /// carries the entry only through its closure, so look it up again).
    static let viewMediaTool = "view_media"

    private func runManifestTool(_ spec: AssistantToolSpec, args: ToolJSON) async -> AssistantToolOutcome {
        guard let entry = manifest?.entry(named: spec.name) else {
            return .init(kind: .failed, tool: spec.name, error: .invalidInput(field: "tool", reason: "unknown tool \(spec.name)"))
        }
        return await runManifestTool(entry, args: args)
    }

    private func runManifestTool(_ entry: AgentToolManifestEntry, args: ToolJSON) async -> AssistantToolOutcome {
        let icon = Self.icon(for: entry.effect)
        // Live screen state the core cannot see: served in-process, as the
        // Mac MCP server does.
        if entry.name == ReviewContextTool.name {
            guard let snapshot = ReviewContextTool.snapshot(for: toolbox.profile),
                  let response = try? ReviewContextTool.response(
                      snapshot, currentDeckName: await toolbox.deckFullName(snapshot.currentDeckId)
                  ) else {
                return .init(kind: .failed, tool: entry.name, text: "No review session is open.", error: .unavailable, icon: icon)
            }
            return Self.outcome(response, icon: icon)
        }
        do {
            let result = try await runner.run(entry: entry, args: args, tier: tier) { [weak self] plan, entry in
                self?.report(AssistantStep(
                    icon: icon,
                    text: entry.effect == .destructive
                        ? L10n.text("Waiting for you to confirm \(entry.name)")
                        : L10n.text("Waiting for you to review \(entry.name)"),
                    state: .running
                ))
                let proposal = ToolProposal(
                    tool: entry.name, effect: entry.effect,
                    preview: plan.text, structured: plan.structured, args: args, planToken: plan.planToken ?? ""
                )
                return await self?.reviewProposal(proposal) ?? false
            }
            if result.declined {
                return .init(
                    kind: .declined, tool: entry.name,
                    text: L10n.text("You declined this change. Nothing was saved."), icon: icon
                )
            }
            var outcome = Self.outcome(result.response, icon: icon)
            if entry.effect == .destructive, let checkpoint = result.response.checkpoint {
                outcome.text += " (\(checkpoint))"
            }
            return outcome
        } catch {
            return Self.failure(error, tool: entry.name, icon: icon)
        }
    }

    // MARK: Core transport

    func callCore(_ request: AgentToolCallRequest) async throws -> AgentToolCallResponse {
        try await runner.callCore(request)
    }

    // MARK: Outcome mapping

    private static func outcome(_ response: AgentToolCallResponse, icon: String) -> AssistantToolOutcome {
        let kind: AssistantToolOutcome.Kind
        switch response.status {
        case .ok: kind = .ok
        case .proposed: kind = .proposed
        case .committed: kind = .committed
        }
        return AssistantToolOutcome(
            kind: kind,
            tool: response.tool,
            text: response.text,
            structured: ManifestAdapters.jsonValue(response.structured),
            icon: icon
        )
    }

    private static func failure(_ error: any Error, tool: String, icon: String) -> AssistantToolOutcome {
        let toolError = error as? AgentToolError
        return AssistantToolOutcome(
            kind: .failed, tool: tool,
            text: toolError?.errorDescription ?? AssistantToolRegistry.describe(error),
            error: toolError,
            icon: icon
        )
    }

    private static func icon(for effect: AgentToolEffect) -> String {
        switch effect {
        case .read: "magnifyingglass"
        case .write: "pencil"
        case .destructive: "trash"
        }
    }

    private static func describe(_ error: any Error) -> String {
        (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

extension AssistantToolSpec {
    /// The step icon for a spec, by effect.
    var icon: String {
        switch effect {
        case .read: "magnifyingglass"
        case .write: "pencil"
        case .destructive: "trash"
        }
    }
}
