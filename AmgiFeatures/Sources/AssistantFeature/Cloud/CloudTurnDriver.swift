import Foundation

/// Retry policy for one cloud round: 429, 5xx and dropped streams retry with
/// backoff, up to 3 attempts total. Tool calls run only after a round
/// finishes, so a retried stream re-sends the same conversation input and
/// never replays a tool call that already committed.
struct CloudRetryPolicy: Sendable {
    var maxAttempts = 3
    /// Injectable so tests don't actually sleep.
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    /// 429, any 5xx, a dropped stream (`interrupted`) or a network-level
    /// `URLError`. Auth failures (401) and provider rejections are not
    /// retried — they have their own handling and would just fail again.
    static func isRetryable(_ error: any Error) -> Bool {
        if error is CancellationError { return false }
        if error is URLError { return true }
        guard let cloud = error as? AssistantCloudError else { return false }
        switch cloud {
        case .http(let status, _): return status == 429 || (500...599).contains(status)
        case .interrupted: return true
        default: return false
        }
    }

    /// Exponential backoff: 1s, 2s, 4s between attempts.
    func delay(attempt: Int) -> Duration {
        .seconds(Double(1 << max(0, attempt - 1)))
    }

    func withRetry<T>(_ operation: @Sendable () async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            do {
                return try await operation()
            } catch {
                attempt += 1
                guard attempt < maxAttempts, Self.isRetryable(error) else { throw error }
                try Task.checkCancellation()
                try await sleep(delay(attempt: attempt))
            }
        }
    }
}

/// Drives one cloud turn's tool rounds: the step budget and the retry policy
/// live here, provider-agnostic, so every cloud provider runs the same loop.
/// The engine wires the stream, the consent gate and the tool runner; tests
/// wire fakes.
struct CloudTurnDriver: Sendable {
    /// Step budget: 24 tool rounds, then the turn ends with a visible
    /// Continue action (the engine offers it), never silently.
    var maxToolRounds = 24
    var retry = CloudRetryPolicy()
    /// Streams one round (provider quirks like 401 refresh live inside).
    var streamRound: @Sendable (inout CloudConversation, AssistantProvider) async throws -> CloudRound
    /// The cloud-consent gate, re-checked per attempt — no cloud request
    /// goes out without it.
    var consent: @MainActor @Sendable (AssistantProvider) throws -> Void
    var checkCancellation: @Sendable () throws -> Void
    /// Runs a finished round's tool calls, returning their results in order.
    /// Main-actor isolated: the engine runs the review sheets from here.
    var runTools: @MainActor @Sendable (CloudConversation, [CloudToolCall]) async throws -> [(CloudToolCall, String)]
    /// Images the round's tools produced (viewCardImages), handed over once
    /// and sent with the next request.
    var takeToolImages: @MainActor @Sendable () -> [AssistantAttachment] = { [] }

    enum Result: Sendable, Equatable {
        /// The model answered in prose (or called nothing).
        case finished
        /// The step budget ran out; the returned conversation resumes on Continue.
        case budgetExhausted
    }

    func run(
        conversation: CloudConversation, provider: AssistantProvider
    ) async throws -> (Result, CloudConversation) {
        // Boxed so the @Sendable stream closure can mutate it (inout capture
        // of a local var is not allowed across concurrency domains).
        let box = ConversationBox(conversation)
        var rounds = 0
        while true {
            try checkCancellation()
            try await consent(provider)
            let round = try await retry.withRetry {
                try await streamRound(&box.value, provider)
            }
            guard !round.calls.isEmpty else { return (.finished, box.value) }
            rounds += 1
            let results = try await runTools(box.value, round.calls)
            box.value.append(round, results: results, images: await takeToolImages())
            if rounds >= maxToolRounds { return (.budgetExhausted, box.value) }
        }
    }
}

private final class ConversationBox: @unchecked Sendable {
    var value: CloudConversation
    init(_ value: CloudConversation) { self.value = value }
}
