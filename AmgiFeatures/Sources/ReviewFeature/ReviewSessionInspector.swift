import SwiftUI
import AmgiTheme
import AmgiUI
import AmgiReviewCore
import AmgiAppCore
import AnkiKit

/// Shared layout limits for roomy review windows. Keeping these as constants
/// makes the responsive behavior testable without launching a multi-window UI.
enum ReviewLayoutMetrics {
    static let contentMaxWidth: CGFloat = 980
    static let compactRatingMaxWidth: CGFloat = 720
    static let macRatingMaxWidth: CGFloat = 600
}

/// Optional study inspector for regular-width iPad and every macOS review
/// window. It answers what a learner glances at mid-session — where am I, how
/// far along, how is it going, and how well do I know this card — and is
/// observational only: every mutation still goes through `ReviewSession`.
struct ReviewSessionInspector: View {
    let session: ReviewSession

    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AmgiSpacing.xl) {
                header
                remainingSection
                sessionSection
                if session.currentCardId != nil, !session.isFinished {
                    currentCardSection
                }
            }
            .padding(.horizontal, AmgiSpacing.lg)
            .padding(.vertical, AmgiSpacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
        .background(palette.background)
    }

    // MARK: - Header

    private var deckPath: [String] {
        let name = session.activeDeckName.isEmpty ? session.deckName : session.activeDeckName
        return name.components(separatedBy: "::").filter { !$0.isEmpty }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: AmgiSpacing.xs) {
            Text(L10n.text("Studying").uppercased(with: L10n.locale))
                .amgiFont(.micro)
                .foregroundStyle(palette.textTertiary)
            Text(deckPath.last ?? L10n.text("Review"))
                .amgiFont(.bodyEmphasis)
                .foregroundStyle(palette.textPrimary)
                .lineLimit(2)
            if deckPath.count > 1 {
                Text(deckPath.dropLast().joined(separator: " › "))
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(2)
            }
        }
    }

    // MARK: - Left today

    private var remainingSection: some View {
        section(L10n.text("Left today"), trailing: timeLeftLabel) {
            HStack(spacing: AmgiSpacing.sm) {
                countTile(L10n.text("New"), session.remainingCounts.newCount, palette.cardStateNew)
                countTile(L10n.text("Learning"), session.remainingCounts.learnCount, palette.cardStateLearning)
                countTile(L10n.text("Review"), session.remainingCounts.reviewCount, palette.cardStateReview)
            }
        }
    }

    private func countTile(_ title: String, _ value: Int, _ color: Color) -> some View {
        VStack(spacing: AmgiSpacing.xxs) {
            Text(max(value, 0).formatted())
                .amgiFont(.cardTitle, .monospacedDigits)
                .foregroundStyle(value > 0 ? color : palette.textTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(title)
                .amgiFont(.micro)
                .foregroundStyle(palette.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, AmgiSpacing.md)
        .background(
            color.opacity(value > 0 ? 0.10 : 0.04),
            in: RoundedRectangle(cornerRadius: AmgiRadius.control, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }

    /// Average pace so far times what is left. Hidden until a few answers
    /// give the average something to stand on.
    private var timeLeftLabel: String? {
        let answered = session.sessionStats.reviewed
        let left = max(session.remainingCounts.total, 0)
        guard answered >= 3, left > 0 else { return nil }
        let seconds = Double(session.sessionStats.totalTimeMs) / 1_000 / Double(answered) * Double(left)
        return L10n.format("About %@", [Self.duration(seconds)])
    }

    // MARK: - This session

    private var sessionSection: some View {
        section(L10n.text("This session")) {
            VStack(alignment: .leading, spacing: AmgiSpacing.md) {
                HStack(spacing: AmgiSpacing.sm) {
                    statTile(L10n.text("Answered"), session.sessionStats.reviewed.formatted())
                    statTile(L10n.text("Correct"), accuracyLabel)
                }
                HStack(spacing: AmgiSpacing.sm) {
                    statTile(L10n.text("Streak"), streakLabel)
                    statTile(L10n.text("Per card"), perCardLabel)
                }
                if session.sessionStats.reviewed > 0 {
                    ratingBreakdown
                }
                if session.dailyCompletedToday > 0 {
                    HStack(spacing: AmgiSpacing.xs) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(palette.positive)
                        Text(L10n.format("%@ cards done for today", [session.dailyCompletedToday.formatted()]))
                            .foregroundStyle(palette.textSecondary)
                    }
                    .amgiFont(.caption)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func statTile(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: AmgiSpacing.xxs) {
            Text(value)
                .amgiFont(.bodyEmphasis, .monospacedDigits)
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(title)
                .amgiFont(.micro)
                .foregroundStyle(palette.textSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(AmgiSpacing.md)
        .background(
            palette.surface,
            in: RoundedRectangle(cornerRadius: AmgiRadius.control, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }

    private var accuracyLabel: String {
        guard session.sessionStats.reviewed > 0 else { return "–" }
        return session.sessionStats.accuracy.formatted(.percent.precision(.fractionLength(0)))
    }

    private var streakLabel: String {
        let best = session.bestSessionStreak
        guard best > session.correctStreak else { return session.correctStreak.formatted() }
        return L10n.format("%@ · best %@", [session.correctStreak.formatted(), best.formatted()])
    }

    private var perCardLabel: String {
        let answered = session.sessionStats.reviewed
        guard answered > 0 else { return "–" }
        return Self.duration(Double(session.sessionStats.totalTimeMs) / 1_000 / Double(answered))
    }

    /// Again / Hard / Good / Easy as one proportional bar with counts below.
    private var ratingBreakdown: some View {
        let counts = session.sessionRatingCounts
        let parts: [(String, Int, Color)] = [
            (L10n.text("Again"), counts.again, palette.danger),
            (L10n.text("Hard"), counts.hard, palette.warning),
            (L10n.text("Good"), counts.good, palette.positive),
            (L10n.text("Easy"), counts.easy, palette.cardStateNew),
        ]
        let total = max(parts.reduce(0) { $0 + $1.1 }, 1)
        return VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
            GeometryReader { proxy in
                HStack(spacing: 2) {
                    ForEach(parts.indices, id: \.self) { index in
                        let part = parts[index]
                        if part.1 > 0 {
                            Capsule()
                                .fill(part.2)
                                .frame(width: max(4, (proxy.size.width - 6) * CGFloat(part.1) / CGFloat(total)))
                        }
                    }
                }
            }
            .frame(height: 6)
            HStack(spacing: 0) {
                ForEach(parts.indices, id: \.self) { index in
                    let part = parts[index]
                    VStack(spacing: AmgiSpacing.xxs) {
                        Text(part.1.formatted())
                            .amgiFont(.captionBold, .monospacedDigits)
                            .foregroundStyle(part.1 > 0 ? part.2 : palette.textTertiary)
                        Text(part.0)
                            .amgiFont(.micro)
                            .foregroundStyle(palette.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - This card

    private var currentCardSection: some View {
        section(L10n.text("This card")) {
            VStack(alignment: .leading, spacing: AmgiSpacing.md) {
                HStack(spacing: AmgiSpacing.sm) {
                    stateChip
                    if let template = session.templateName, !template.isEmpty {
                        Text(template)
                            .amgiFont(.caption)
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                if let history = session.currentCardHistory {
                    VStack(spacing: AmgiSpacing.sm) {
                        factRow("arrow.counterclockwise", L10n.text("Seen"), seenLabel(history.reviews))
                        if history.lapses > 0 {
                            factRow("exclamationmark.arrow.circlepath", L10n.text("Forgotten"), timesLabel(history.lapses), tint: palette.danger)
                        }
                        if history.intervalDays > 0 {
                            factRow("calendar", L10n.text("Interval"), Self.interval(days: history.intervalDays))
                        }
                    }
                }
                if !tags.isEmpty {
                    tagList
                }
            }
            .padding(AmgiSpacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                palette.surface,
                in: RoundedRectangle(cornerRadius: AmgiRadius.control, style: .continuous)
            )
        }
    }

    private var stateColor: Color {
        switch session.currentCardState {
        case .new: palette.cardStateNew
        case .learning: palette.cardStateLearning
        case .review: palette.cardStateReview
        case .relearning: palette.cardStateRelearn
        }
    }

    private var stateTitle: String {
        switch session.currentCardState {
        case .new: L10n.text("New")
        case .learning: L10n.text("Learning")
        case .review: L10n.text("Review")
        case .relearning: L10n.text("Relearning")
        }
    }

    private var stateChip: some View {
        Text(stateTitle)
            .amgiFont(.captionBold)
            .foregroundStyle(stateColor)
            .padding(.horizontal, AmgiSpacing.sm)
            .padding(.vertical, AmgiSpacing.xxs)
            .background(stateColor.opacity(0.14), in: Capsule())
    }

    private func factRow(_ symbol: String, _ title: String, _ value: String, tint: Color? = nil) -> some View {
        HStack(spacing: AmgiSpacing.sm) {
            Image(systemName: symbol)
                .foregroundStyle(tint ?? palette.textTertiary)
                .frame(width: 18)
            Text(title)
                .foregroundStyle(palette.textSecondary)
            Spacer(minLength: AmgiSpacing.sm)
            Text(value)
                .foregroundStyle(tint ?? palette.textPrimary)
                .monospacedDigit()
        }
        .amgiFont(.caption)
        .accessibilityElement(children: .combine)
    }

    private func seenLabel(_ reviews: Int) -> String {
        reviews == 0 ? L10n.text("First time") : timesLabel(reviews)
    }

    private func timesLabel(_ count: Int) -> String {
        count == 1 ? L10n.text("Once") : L10n.format("%@ times", [count.formatted()])
    }

    private var tags: [String] {
        (session.currentNote?.tags ?? "")
            .split(separator: " ")
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    private var tagList: some View {
        ScrollView(.horizontal) {
            HStack(spacing: AmgiSpacing.xs) {
                ForEach(tags, id: \.self) { tag in
                    Text(tag.components(separatedBy: "::").last ?? tag)
                        .amgiFont(.micro)
                        .foregroundStyle(palette.textSecondary)
                        .padding(.horizontal, AmgiSpacing.sm)
                        .padding(.vertical, AmgiSpacing.xxs)
                        .background(palette.background, in: Capsule())
                        .help(tag)
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    // MARK: - Chrome

    @ViewBuilder
    private func section<Content: View>(
        _ title: String,
        trailing: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .amgiFont(.captionBold)
                    .foregroundStyle(palette.textPrimary)
                Spacer(minLength: AmgiSpacing.sm)
                if let trailing {
                    Text(trailing)
                        .amgiFont(.micro)
                        .foregroundStyle(palette.textSecondary)
                }
            }
            content()
        }
    }

    static func duration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(max(total, 1))s" }
        let minutes = total / 60
        if minutes < 60 {
            let rest = total % 60
            return rest == 0 || minutes >= 10 ? "\(minutes)m" : "\(minutes)m \(rest)s"
        }
        return "\(minutes / 60)h \(minutes % 60)m"
    }

    static func interval(days: Int) -> String {
        if days < 31 { return days == 1 ? L10n.text("1 day") : L10n.format("%@ days", [days.formatted()]) }
        if days < 365 {
            let months = (Double(days) / 30.4).formatted(.number.precision(.fractionLength(0...1)))
            return L10n.format("%@ mo", [months])
        }
        let years = (Double(days) / 365).formatted(.number.precision(.fractionLength(0...1)))
        return L10n.format("%@ yr", [years])
    }
}
