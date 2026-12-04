import SwiftUI
import AmgiAppCore
import AmgiUI
import AnkiKit

/// The end of a review, once nothing is left today.
struct ReviewCelebrationCard: View {
    let deckName: String
    let sessionStats: SessionStats
    let dailyCompletedToday: Int
    let bestSessionStreak: Int
    let ratingBreakdown: SessionRatingBreakdown
    let onDismiss: () -> Void

    init(
        deckName: String,
        sessionStats: SessionStats,
        dailyCompletedToday: Int,
        bestSessionStreak: Int = 0,
        ratingBreakdown: SessionRatingBreakdown = .init(),
        onDismiss: @escaping () -> Void
    ) {
        self.deckName = deckName
        self.sessionStats = sessionStats
        self.dailyCompletedToday = dailyCompletedToday
        self.bestSessionStreak = bestSessionStreak
        self.ratingBreakdown = ratingBreakdown
        self.onDismiss = onDismiss
    }

    var body: some View {
        let accuracyPercent = sessionStats.reviewed > 0 ? Int(sessionStats.accuracy * 100) : nil
        let outcome = SquirrelSessionOutcome(
            reviewed: sessionStats.reviewed,
            accuracyPercent: accuracyPercent,
            graduatedToday: dailyCompletedToday,
            bestStreak: bestSessionStreak
        )
        SessionDoneContent(
            title: title,
            subtitle: subtitle,
            reviewed: sessionStats.reviewed,
            accuracyPercent: accuracyPercent,
            timeLabel: formattedTime(sessionStats.totalTimeMs),
            graduatedToday: dailyCompletedToday,
            bestStreak: bestSessionStreak,
            averageSecondsPerCard: averageSecondsPerCard,
            ratingBreakdown: ratingBreakdown.total > 0 ? ratingBreakdown : nil,
            heroMedia: .custom { replayID, onComplete in
                AnyView(
                    SquirrelRiveHeroView(
                        outcome: outcome,
                        replayID: replayID,
                        onBuryComplete: onComplete
                    )
                )
            },
            onDone: onDismiss
        )
    }

    private var averageSecondsPerCard: Double? {
        guard sessionStats.reviewed > 0, sessionStats.totalTimeMs > 0 else { return nil }
        return Double(sessionStats.totalTimeMs) / 1000.0 / Double(sessionStats.reviewed)
    }

    private var title: String {
        let name = deckName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name == "All Decks" { return L10n.text("Done for today") }
        return name.components(separatedBy: "::").last ?? name
    }

    private var subtitle: String {
        let name = deckName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name == "All Decks" {
            return L10n.text("Nothing left across your decks.")
        }
        return L10n.text("Nothing left in this deck.")
    }

    private func formattedTime(_ ms: Int) -> String {
        let totalSeconds = max(0, ms / 1000)
        if totalSeconds < 60 { return "\(totalSeconds)s" }
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        if minutes < 60 {
            return seconds > 0 ? "\(minutes)m \(seconds)s" : "\(minutes)m"
        }
        let hours = minutes / 60
        let remMinutes = minutes % 60
        return remMinutes > 0 ? "\(hours)h \(remMinutes)m" : "\(hours)h"
    }
}
