import Foundation

/// Dynamic post-bury emotional state driven programmatically from the review
/// session outcome so the squirrel never wears a single static smile.
enum SquirrelMood: Int, CaseIterable, Equatable, Sendable {
    /// Calm, curious, alert (e.g. opened an already-finished deck).
    case focused = 0
    /// Gritty, brow-furrowed determination after a tough session (< 55% accuracy).
    case determined = 1
    /// Satisfied, relieved exhale after a solid effort (55–74% accuracy).
    case relieved = 2
    /// Confident, proud smirk after a strong session (75–89% accuracy).
    case proud = 3
    /// Full triumphant celebration after an ace session (>= 90% accuracy).
    case ecstatic = 4

    static func forSession(reviewed: Int, accuracyPercent: Int?) -> SquirrelMood {
        guard reviewed > 0, let accuracy = accuracyPercent else {
            return .focused
        }
        switch accuracy {
        case 90...: return .ecstatic
        case 75..<90: return .proud
        case 55..<75: return .relieved
        default: return .determined
        }
    }
}

/// Session summary handed to the Rive state machine to drive expression,
/// intensity, and game-like progression inputs.
struct SquirrelSessionOutcome: Equatable, Sendable {
    let reviewed: Int
    let accuracyPercent: Int?
    let graduatedToday: Int
    let bestStreak: Int

    var mood: SquirrelMood {
        SquirrelMood.forSession(reviewed: reviewed, accuracyPercent: accuracyPercent)
    }

    var accuracyNumber: Double {
        Double(accuracyPercent ?? 100)
    }
}

/// Shared contract between Amgi's Swift runtime and `squirrel_bury.riv`.
/// Keep these identifiers in lockstep with `Design/Rive/SquirrelBury/RIG_SPEC.md`.
enum SquirrelMascotContract {
    static let fileName = "squirrel_bury"
    static let fileExtension = "riv"
    static let artboardName = "SquirrelScene"
    static let stateMachineName = "BuryAcorn"

    /// Exact slam frame beat in `Bury_OneSwing` (frame 33 @ 60fps) used to fire
    /// the impact haptic when the `.riv` does not emit an explicit `acornImpact` event.
    static let impactBeatDelaySeconds: Double = 0.55

    /// Exact settle timing in `Bury_OneSwing` (frame 87 @ 60fps) so the coloured
    /// session stats cascade in right as the squirrel enters its post-bury idle.
    static let fallbackRevealDelaySeconds: Double = 1.45

    enum Input {
        /// Trigger: starts the one-swing Scrat-style acorn bury sequence.
        static let bury = "bury"
        /// Trigger: interactive tap reaction / celebratory hop.
        static let cheer = "cheer"
        /// Number (0...100): session accuracy percentage.
        static let accuracy = "accuracy"
        /// Number (0...N): cards reviewed this session.
        static let cardsReviewed = "cardsReviewed"
        /// Number (0...4): raw value of ``SquirrelMood`` for dynamic facial Solos.
        static let mood = "mood"
        /// Boolean: jumps to settled pose with minimal motion when enabled.
        static let reduceMotion = "reduceMotion"
        /// Boolean: lets the Rive scene tune rim light / glow for dark appearance.
        static let isDarkMode = "isDarkMode"
        /// Number (-1...1): optional horizontal gaze target for pupil tracking.
        static let gazeX = "gazeX"
        /// Number (-1...1): optional vertical gaze target for pupil tracking.
        static let gazeY = "gazeY"
    }

    enum Event: String, Equatable, Sendable {
        /// Emitted on the exact frame the acorn slams into the soil (fires impact haptic).
        case acornImpact = "acornImpact"
        /// Emitted when the bury settles (triggers the coloured session stats cascade).
        case acornBuried = "acornBuried"
        /// Optional hook emitted whenever the squirrel switches facial expression.
        case expressionChanged = "expressionChanged"
    }

    /// Searches `ReviewFeature`'s `Bundle.module` first, then `Bundle.main`.
    static func locateBundledAsset() -> (name: String, bundle: Bundle)? {
        if Bundle.module.url(forResource: fileName, withExtension: fileExtension) != nil {
            return (fileName, Bundle.module)
        }
        if Bundle.main.url(forResource: fileName, withExtension: fileExtension) != nil {
            return (fileName, Bundle.main)
        }
        return nil
    }
}
