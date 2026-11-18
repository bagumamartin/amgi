import AmgiAppCore
import AmgiAppShared
import AmgiReviewCore
import AnkiBackend
import AnkiKit
import AnkiServices
import Dependencies
import Foundation
import FoundationModels

/// The assistant's tool surface: the core's manifest (fetched over the tools
/// service, filtered by the assistant's tier) plus the device-only Swift
/// tools, merged into one spec list that both the cloud and the on-device
/// adapters are generated from. Tool calls to manifest tools go through the
/// core — reads run at once; writes plan, wait for the user's review of the
/// core's proposal, then commit with the plan token (a conflict is reported,
/// never silently retried); destructive tools additionally require an
/// explicit confirmation.
@MainActor
final class AssistantToolRegistry {
    private let toolbox: AssistantToolbox
    let tier: AgentToolTier

    @Dependency(\.agentToolsService) private var agentTools
    @Dependency(\.collectionStore) private var store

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
    var reviewCoordinator: ReviewSessionCoordinator = .shared

    init(toolbox: AssistantToolbox, tier: AgentToolTier) {
        self.toolbox = toolbox
        self.tier = tier
    }

    /// Fetches the manifest once per registry. Failures leave the device
    /// tools working; the error is surfaced through `manifestError`.
    func refreshManifest() async {
        let tools = agentTools
        do {
            manifest = try await backendOffload { try tools.listManifest() }
            manifestError = nil
        } catch {
            manifestError = error
        }
    }

    /// All specs: manifest entries the tier allows, then the device tools.
    var specs: [AssistantToolSpec] {
        let fromManifest: [AssistantToolSpec] = (manifest?.tools ?? [])
            .filter { $0.tier <= tier }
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
            if spec.inputSchema["properties"]?.object?.isEmpty == true {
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
    private func runManifestTool(_ spec: AssistantToolSpec, args: ToolJSON) async -> AssistantToolOutcome {
        guard let entry = manifest?.entry(named: spec.name) else {
            return .init(kind: .failed, tool: spec.name, error: .invalidInput(field: "tool", reason: "unknown tool \(spec.name)"))
        }
        return await runManifestTool(entry, args: args)
    }

    private func runManifestTool(_ entry: AgentToolManifestEntry, args: ToolJSON) async -> AssistantToolOutcome {
        let icon = Self.icon(for: entry.effect)
        switch entry.effect {
        case .read:
            do {
                let response = try await callCore(.init(tool: entry.name, args: args, tier: tier))
                return Self.outcome(response, icon: icon)
            } catch {
                return Self.failure(error, tool: entry.name, icon: icon)
            }
        case .write, .destructive:
            // Plan: the core computes the proposal without mutating.
            let plan: AgentToolCallResponse
            do {
                plan = try await callCore(.init(tool: entry.name, args: args, tier: tier, commit: false))
            } catch {
                return Self.failure(error, tool: entry.name, icon: icon)
            }
            guard plan.status == .proposed, let token = plan.planToken else {
                // Reads disguised as writes or an engine quirk: treat as done.
                return Self.outcome(plan, icon: icon)
            }
            let proposal = ToolProposal(
                tool: entry.name, effect: entry.effect,
                preview: plan.text, structured: plan.structured, args: args, planToken: token
            )
            report(AssistantStep(
                icon: icon,
                text: entry.effect == .destructive
                    ? L10n.text("Waiting for you to confirm \(entry.name)")
                    : L10n.text("Waiting for you to review \(entry.name)"),
                state: .running
            ))
            guard await reviewProposal(proposal) else {
                return .init(
                    kind: .declined, tool: entry.name,
                    text: L10n.text("You declined this change. Nothing was saved."), icon: icon
                )
            }
            // Commit with the plan token; destructive calls also carry
            // confirm: true (the core requires it) and take a snapshot first.
            var commitArgs = args
            if entry.effect == .destructive, var object = args.object {
                object["confirm"] = .bool(true)
                commitArgs = .object(object)
            }
            // Same guards as the assistant's own saves: never write under an
            // open review, and hold the mutation lease while committing.
            guard !reviewCoordinator.hasActiveSession else {
                return Self.failure(
                    AgentToolError.invalidInput(field: "", reason: L10n.text("Finish or close the review first, then try again")),
                    tool: entry.name, icon: icon
                )
            }
            guard reviewCoordinator.beginMutation() else {
                return Self.failure(AgentToolError.unavailable, tool: entry.name, icon: icon)
            }
            defer { reviewCoordinator.endMutation() }
            do {
                let committed = try await callCore(.init(
                    tool: entry.name, args: commitArgs, tier: tier,
                    commit: true, planToken: token
                ))
                // The core reports no OpChanges, so refresh every screen.
                store.apply(.all)
                var outcome = Self.outcome(committed, icon: icon)
                if entry.effect == .destructive, let checkpoint = committed.checkpoint {
                    outcome.text += " (\(checkpoint))"
                }
                return outcome
            } catch {
                return Self.failure(error, tool: entry.name, icon: icon)
            }
        }
    }

    // MARK: Core transport

    func callCore(_ request: AgentToolCallRequest) async throws -> AgentToolCallResponse {
        let tools = agentTools
        return try await backendOffload { try tools.call(request) }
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
