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
/// saves use — never on the card under review, and holding the mutation
/// lease while committing. The caller decides how a proposal is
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
            // While a review is open, writes still go through unless they
            // touch the card on screen (or would unwind the review itself);
            // the mutation lease serializes them with the review's answers.
            if reviewCoordinator.hasActiveSession,
               let reason = Self.reviewConflict(tool: entry.name, args: commitArgs) {
                throw AgentToolError.invalidInput(field: "", reason: reason)
            }
            guard await acquireMutation() else {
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

    /// Waits briefly for an in-flight review answer to finish instead of
    /// failing the agent's write outright.
    private func acquireMutation() async -> Bool {
        for _ in 0..<40 {
            if reviewCoordinator.beginMutation() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    /// Why a write cannot run while a review is open, or nil when it can.
    /// Only the card on screen (and its note) is off limits, plus the two
    /// operations that would pull the review out from under the user:
    /// engine undo (it would unwind review answers) and deleting a deck.
    nonisolated static func reviewConflict(
        tool: String,
        args: ToolJSON,
        snapshot: ReviewSessionSnapshot? = ReviewSessionContext.shared.currentSnapshot()
    ) -> String? {
        switch tool {
        case "undo_last_action":
            return L10n.text("Undo is unavailable during a review — it would undo your review answers. Finish or close the review first.")
        case "delete_deck":
            return L10n.text("Decks can't be deleted during a review. Finish or close the review first.")
        default:
            break
        }
        guard let snapshot else { return nil }
        let busy = L10n.text("That card is on screen in the current review. Answer or skip it, then try again.")
        func ids(_ value: ToolJSON?) -> [Int64] {
            switch value {
            case .number(let number)?: return [Int64(number)]
            case .string(let string)?: return Int64(string).map { [$0] } ?? []
            case .array(let values)?: return values.flatMap { ids($0) }
            default: return []
            }
        }
        if let noteID = snapshot.currentNoteId,
           ids(args["note_id"]).contains(noteID) || ids(args["note_ids"]).contains(noteID) {
            return busy
        }
        if let cardID = snapshot.currentCardId, ids(args["card_ids"]).contains(cardID) {
            return busy
        }
        return nil
    }
}
