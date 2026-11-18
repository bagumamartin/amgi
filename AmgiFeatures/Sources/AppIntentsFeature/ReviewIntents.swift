public import AppIntents
import AmgiAppCore
import AmgiAppShared
import AmgiReviewCore
public import AnkiKit
import Foundation

// MARK: - Rating enum

/// Siri-facing review rating. The mapping to the engine's `Rating` is a pure
/// function so the tests can pin it without a review session.
public enum ReviewRating: String, AppEnum {
    case again, hard, good, easy

    public static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Rating")

    public static let caseDisplayRepresentations: [ReviewRating: DisplayRepresentation] = [
        .again: DisplayRepresentation(title: "Again", subtitle: "Forgot it", image: .init(systemName: "arrow.counterclockwise.circle.fill")),
        .hard: DisplayRepresentation(title: "Hard", subtitle: "Remembered with effort", image: .init(systemName: "exclamationmark.circle.fill")),
        .good: DisplayRepresentation(title: "Good", subtitle: "Remembered", image: .init(systemName: "checkmark.circle.fill")),
        .easy: DisplayRepresentation(title: "Easy", subtitle: "No effort", image: .init(systemName: "star.circle.fill")),
    ]

    public var rating: Rating {
        switch self {
        case .again: return .again
        case .hard: return .hard
        case .good: return .good
        case .easy: return .easy
        }
    }

    public var displayTitle: String {
        switch self {
        case .again: return "Again"
        case .hard: return "Hard"
        case .good: return "Good"
        case .easy: return "Easy"
        }
    }
}

// MARK: - Answer the current card

/// Rates the card currently on screen in the active review session. The
/// session object is reached through `ActiveReviewSessionRegistry` — never
/// the engine directly — and only the lease-owning session is registered.
public struct AnswerCardIntent: AppIntent {
    public init() {}

    public static let title: LocalizedStringResource = "Answer Card"
    public static let description = IntentDescription(
        "Rates the card currently on screen in the active Ijuka review session."
    )
    public static let openAppWhenRun = true
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Rating", requestValueDialog: "How well did you know it: again, hard, good, or easy?")
    public var rating: ReviewRating

    public static var parameterSummary: some ParameterSummary {
        Summary("Answer the current card \(\.$rating)")
    }

    @available(iOS 26.0, macOS 26.0, *)
    public static var supportedModes: IntentModes { .foreground(.dynamic) }

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let session = ActiveReviewSessionRegistry.shared.current,
              session.isProfileCurrent,
              !session.isFinished,
              session.currentCardId != nil
        else {
            throw ToolIntentError.noActiveReview
        }
        session.answer(rating: rating.rating)
        if let error = session.answerError {
            throw ToolIntentError.reviewFailed(error)
        }
        return .result(dialog: "Rated the current card \(rating.displayTitle).")
    }
}

// MARK: - Reveal the answer

public struct ShowAnswerIntent: AppIntent {
    public init() {}

    public static let title: LocalizedStringResource = "Show Answer"
    public static let description = IntentDescription(
        "Reveals the answer side of the card currently on screen in the active review session."
    )
    public static let openAppWhenRun = true
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    public static var parameterSummary: some ParameterSummary {
        Summary("Show the answer of the current card")
    }

    @available(iOS 26.0, macOS 26.0, *)
    public static var supportedModes: IntentModes { .foreground(.dynamic) }

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let session = ActiveReviewSessionRegistry.shared.current,
              session.isProfileCurrent,
              !session.isFinished,
              session.currentCardId != nil
        else {
            throw ToolIntentError.noActiveReview
        }
        if !session.showAnswer {
            session.revealAnswer()
        }
        return .result(dialog: session.showAnswer ? "The answer is showing." : "Showing the answer.")
    }
}
