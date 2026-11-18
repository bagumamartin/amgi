import AmgiAppCore
import AnkiBackend
public import AmgiReviewCore
public import AnkiKit
import AnkiServices
import Dependencies
import Foundation

/// The outcome of one manifest tool run through the shared runner. `declined`
/// is true when a write's proposal was rejected by `approveProposal` — nothing
/// was committed in that case.
public struct AgentToolRunResult: Sendable {
    public var response: AgentToolCallResponse
    public var declined: Bool

    public init(response: AgentToolCallResponse, declined: Bool = false) {
        self.response = response
        self.declined = declined
    }
}

/// The shared plan/commit runner for the tool core's manifest tools. Both the
/// in-app assistant and the MCP server run every tool through this one path:
/// reads call the core once; writes plan first (commit: false) and only apply
/// on commit with the plan token, under the same guards the assistant's own
/// saves use — never while a review session is active, and holding the
/// mutation lease while committing. The caller decides how a proposal is
/// approved: the assistant presents it to the user, MCP commits directly.
@MainActor
public final class AgentToolRunner {
    @Dependency(\.agentToolsService) private var agentTools
    @Dependency(\.collectionStore) private var store

    /// Serializes commits with review sessions; tests use an isolated one.
    public var reviewCoordinator: ReviewSessionCoordinator = .shared

    public init() {}

    /// Fetches the tool manifest from the core (service 201, method 0).
    public func listManifest() async throws -> AgentToolManifest {
        let tools = agentTools
        return try await backendOffload { try tools.listManifest() }
    }

    /// One raw call to the core (service 201, method 1).
    public func callCore(_ request: AgentToolCallRequest) async throws -> AgentToolCallResponse {
        let tools = agentTools
        return try await backendOffload { try tools.call(request) }
    }

    /// Runs one manifest tool. `approveProposal` is called with the core's
    /// plan (a `proposed` response carrying the plan token) before anything
    /// is committed; returning false declines the change.
    public func run(
        entry: AgentToolManifestEntry,
        args: ToolJSON,
        tier: AgentToolTier,
        approveProposal: @MainActor @Sendable (AgentToolCallResponse, AgentToolManifestEntry) async -> Bool
    ) async throws -> AgentToolRunResult {
        switch entry.effect {
        case .read:
            let response = try await callCore(.init(tool: entry.name, args: args, tier: tier))
            return AgentToolRunResult(response: response)
        case .write, .destructive:
            // Plan: the core computes the proposal without mutating.
            let plan = try await callCore(.init(tool: entry.name, args: args, tier: tier, commit: false))
            guard plan.status == .proposed, let token = plan.planToken else {
                // Reads disguised as writes or an engine quirk: treat as done.
                return AgentToolRunResult(response: plan)
            }
            guard await approveProposal(plan, entry) else {
                return AgentToolRunResult(response: plan, declined: true)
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
                throw AgentToolError.invalidInput(
                    field: "",
                    reason: L10n.text("Finish or close the review first, then try again")
                )
            }
            guard reviewCoordinator.beginMutation() else {
                throw AgentToolError.unavailable
            }
            defer { reviewCoordinator.endMutation() }
            let committed = try await callCore(.init(
                tool: entry.name, args: commitArgs, tier: tier,
                commit: true, planToken: token
            ))
            // The core reports no OpChanges, so refresh every screen.
            store.apply(.all)
            return AgentToolRunResult(response: committed)
        }
    }
}
