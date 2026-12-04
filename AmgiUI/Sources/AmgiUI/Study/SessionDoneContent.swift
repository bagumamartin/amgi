public import SwiftUI
import AmgiTheme

/// Rating distribution for a finished review session.
public struct SessionRatingBreakdown: Equatable, Sendable {
    public let again: Int
    public let hard: Int
    public let good: Int
    public let easy: Int

    public var total: Int { again + hard + good + easy }

    public init(again: Int = 0, hard: Int = 0, good: Int = 0, easy: Int = 0) {
        self.again = max(0, again)
        self.hard = max(0, hard)
        self.good = max(0, good)
        self.easy = max(0, easy)
    }
}

/// Review session end screen: plays the mascot hero animation first, then
/// cascades in coloured session stats styled with Amgi's shared card, tile,
/// hairline, and prominent-button primitives.
public struct SessionDoneContent: View {
    let title: String
    let subtitle: String
    let reviewed: Int
    let accuracyPercent: Int?
    let timeLabel: String
    let graduatedToday: Int
    let bestStreak: Int
    let averageSecondsPerCard: Double?
    let ratingBreakdown: SessionRatingBreakdown?
    let heroMedia: SessionDoneHeroMedia
    /// Fixed animation timestamp for static previews and snapshots; `nil` runs live.
    let stillTime: Double?
    /// Wraps content in a `ScrollView` for live screens; off-screen snapshots
    /// set this to `false` so `ImageRenderer` captures the full layout.
    let embedsInScrollView: Bool
    let onDone: () -> Void

    @State private var replayID: Int = 0
    @State private var revealStage: Int = 0
    @State private var displayedReviewed: Int = 0
    @State private var displayedAccuracy: Int = 0
    @State private var revealTask: Task<Void, Never>?

    @Environment(\.palette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        title: String,
        subtitle: String,
        reviewed: Int,
        accuracyPercent: Int?,
        timeLabel: String,
        graduatedToday: Int,
        bestStreak: Int = 0,
        averageSecondsPerCard: Double? = nil,
        ratingBreakdown: SessionRatingBreakdown? = nil,
        heroMedia: SessionDoneHeroMedia = .vectorPlaceholder,
        stillTime: Double? = nil,
        onDone: @escaping () -> Void
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            reviewed: reviewed,
            accuracyPercent: accuracyPercent,
            timeLabel: timeLabel,
            graduatedToday: graduatedToday,
            bestStreak: bestStreak,
            averageSecondsPerCard: averageSecondsPerCard,
            ratingBreakdown: ratingBreakdown,
            heroMedia: heroMedia,
            stillTime: stillTime,
            embedsInScrollView: true,
            onDone: onDone
        )
    }

    init(
        title: String,
        subtitle: String,
        reviewed: Int,
        accuracyPercent: Int?,
        timeLabel: String,
        graduatedToday: Int,
        bestStreak: Int = 0,
        averageSecondsPerCard: Double? = nil,
        ratingBreakdown: SessionRatingBreakdown? = nil,
        heroMedia: SessionDoneHeroMedia = .vectorPlaceholder,
        stillTime: Double? = nil,
        embedsInScrollView: Bool,
        onDone: @escaping () -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.reviewed = reviewed
        self.accuracyPercent = accuracyPercent
        self.timeLabel = timeLabel
        self.graduatedToday = graduatedToday
        self.bestStreak = bestStreak
        self.averageSecondsPerCard = averageSecondsPerCard
        self.ratingBreakdown = ratingBreakdown
        self.heroMedia = heroMedia
        self.stillTime = stillTime
        self.embedsInScrollView = embedsInScrollView
        self.onDone = onDone
    }

    public var body: some View {
        Group {
            if embedsInScrollView {
                ScrollView {
                    contentStack
                }
            } else {
                contentStack
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            // Tapping anywhere during the opening animation skips straight
            // to the full stats reveal so fast reviewers are never blocked.
            if revealStage < 6 {
                showAllImmediately()
            }
        }
        .onDisappear {
            revealTask?.cancel()
            revealTask = nil
        }
        .amgiScreenCanvas()
    }

    @ViewBuilder
    private var contentStack: some View {
        let isImmediate = reduceMotion || stillTime != nil
        let stage = isImmediate ? 6 : revealStage
        let shownReviewed = isImmediate ? reviewed : displayedReviewed
        let shownAccuracy = isImmediate ? (accuracyPercent ?? 0) : displayedAccuracy

        VStack(spacing: AmgiSpacing.lg) {
            // Act 1: Hero mascot slot (transparent video, still art, or vector placeholder).
            SessionDoneHeroSlot(
                media: heroMedia,
                replayID: replayID,
                stillTime: stillTime,
                onPlantingComplete: { triggerStatsCascade() }
            )
            .padding(.top, AmgiSpacing.xs)

            // Title & deck subtitle.
            VStack(spacing: AmgiSpacing.xs) {
                Text(title)
                    .amgiFont(.displayHero)
                    .foregroundStyle(palette.textPrimary)
                    .multilineTextAlignment(.center)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .amgiFont(.body)
                        .foregroundStyle(palette.textSecondary)
                        .multilineTextAlignment(.center)
                }
            }
            .opacity(stage >= 1 ? 1 : 0)
            .scaleEffect(stage >= 1 ? 1 : 0.96)
            .offset(y: stage >= 1 ? 0 : 8)
            .animation(AmgiMotion.standard, value: stage)

            // Act 2: Three tinted stat tiles congruent with HeroTodayTiles & HeroStreakIndicator.
            HStack(spacing: AmgiSpacing.sm) {
                SessionStatTile(
                    eyebrow: AmgiL10n.text("Reviewed", locale: locale),
                    value: "\(shownReviewed)",
                    numericTransitionValue: Double(shownReviewed),
                    systemImage: "rectangle.stack.fill",
                    tone: palette.warning
                )
                .modifier(StageRevealModifier(visible: stage >= 2))

                SessionStatTile(
                    eyebrow: AmgiL10n.text("Accuracy", locale: locale),
                    value: accuracyPercent != nil ? "\(shownAccuracy)%" : "\u{2014}",
                    numericTransitionValue: accuracyPercent != nil ? Double(shownAccuracy) : nil,
                    systemImage: "target",
                    tone: accuracyTone
                )
                .modifier(StageRevealModifier(visible: stage >= 3))

                SessionStatTile(
                    eyebrow: AmgiL10n.text("Time", locale: locale),
                    value: timeLabel,
                    numericTransitionValue: nil,
                    systemImage: "clock.fill",
                    tone: palette.cardStateNew
                )
                .modifier(StageRevealModifier(visible: stage >= 4))
            }

            // Rating distribution + session highlights inside one elevated AmgiCard
            // matching DeckDetailTile & InsightsCard visual grammar.
            if hasBreakdownOrHighlights {
                SessionDetailsCard(
                    breakdown: ratingBreakdown.flatMap { $0.total > 0 ? $0 : nil },
                    graduatedToday: graduatedToday,
                    bestStreak: bestStreak,
                    averageSecondsPerCard: averageSecondsPerCard
                )
                .modifier(StageRevealModifier(visible: stage >= 5))
            }

            // Native prominent Done action (matches DeckStudyButton) + quiet replay control.
            HStack(spacing: AmgiSpacing.sm) {
                Button(action: onDone) {
                    Text(AmgiL10n.text("Done", locale: locale))
                        .amgiFont(size: 15, weight: .semibold)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .amgiProminentButtonStyle()
                .tint(palette.accent)

                if supportsReplay {
                    Button {
                        replayCelebration()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .amgiFont(size: 15, weight: .semibold, relativeTo: .body)
                            .foregroundStyle(palette.textSecondary)
                            .frame(width: 44, height: 44)
                            .background(
                                palette.surfaceElevated,
                                in: RoundedRectangle(cornerRadius: AmgiRadius.control, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: AmgiRadius.control, style: .continuous)
                                    .strokeBorder(palette.border, lineWidth: 0.5)
                            )
                    }
                    .buttonStyle(.pressScale)
                    .accessibilityLabel(AmgiL10n.text("Replay animation", locale: locale))
                }
            }
            .padding(.top, AmgiSpacing.xs)
            .modifier(StageRevealModifier(visible: stage >= 6))
        }
        .padding(.horizontal, AmgiSpacing.lg)
        .padding(.vertical, AmgiSpacing.lg)
        .frame(maxWidth: 460)
        .frame(maxWidth: .infinity)
    }

    private var hasBreakdownOrHighlights: Bool {
        (ratingBreakdown?.total ?? 0) > 0
            || graduatedToday > 0
            || bestStreak >= 3
            || averageSecondsPerCard != nil
    }

    private var supportsReplay: Bool {
        switch heroMedia {
        case .still: false
        case .video, .custom, .vectorPlaceholder: true
        }
    }

    private var accuracyTone: Color {
        guard let accuracyPercent else { return palette.accent }
        if accuracyPercent >= 85 { return palette.positive }
        if accuracyPercent >= 65 { return palette.warning }
        return palette.accent
    }

    private func triggerStatsCascade() {
        guard revealStage == 0 else { return }
        if reduceMotion {
            showAllImmediately()
            return
        }

        revealTask?.cancel()
        revealTask = Task {
            let steps: [(stage: Int, delayMs: Int)] = [
                (1, 0),
                (2, 85),
                (3, 95),
                (4, 95),
                (5, 100),
                (6, 85),
            ]
            for step in steps {
                if step.delayMs > 0 {
                    do {
                        try await Task.sleep(for: .milliseconds(step.delayMs))
                    } catch {
                        return
                    }
                }
                guard !Task.isCancelled else { return }
                withAnimation(AmgiMotion.standard) {
                    revealStage = step.stage
                }
                if step.stage == 2 {
                    animateCounter(target: reviewed) { displayedReviewed = $0 }
                } else if step.stage == 3, let accuracyPercent {
                    animateCounter(target: accuracyPercent) { displayedAccuracy = $0 }
                }
            }
        }
    }

    private func animateCounter(target: Int, update: @escaping @MainActor (Int) -> Void) {
        guard target > 0 else {
            update(0)
            return
        }
        let ticks = min(14, max(4, target))
        Task {
            for tick in 1...ticks {
                do {
                    try await Task.sleep(for: .milliseconds(24))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                let progress = Double(tick) / Double(ticks)
                let eased = 1 - pow(1 - progress, 2.2)
                let value = tick == ticks ? target : max(1, Int((Double(target) * eased).rounded()))
                withAnimation(AmgiMotion.quick) {
                    update(value)
                }
            }
        }
    }

    private func showAllImmediately() {
        revealTask?.cancel()
        revealTask = nil
        withAnimation(AmgiMotion.standard) {
            revealStage = 6
            displayedReviewed = reviewed
            displayedAccuracy = accuracyPercent ?? 0
        }
    }

    private func replayCelebration() {
        revealTask?.cancel()
        revealTask = nil
        withAnimation(AmgiMotion.quick) {
            revealStage = 0
            displayedReviewed = 0
            displayedAccuracy = 0
        }
        replayID += 1
    }
}

// MARK: - Tinted Stat Tile (Amgi-native)

/// One primary session stat tile: matches `HeroStatTile` and `HeroStreakIndicator`
/// with a quiet `surfaceElevated` backing, subtle semantic colour wash, `0.5pt`
/// tinted hairline border, uppercase eyebrow, and coloured monospaced numeral.
private struct SessionStatTile: View {
    let eyebrow: String
    let value: String
    let numericTransitionValue: Double?
    let systemImage: String
    let tone: Color

    @Environment(\.palette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AmgiRadius.inset, style: .continuous)
        let tintWash = tone.opacity(colorScheme == .dark ? 0.14 : 0.08)
        let borderColor = tone.opacity(colorScheme == .dark ? 0.36 : 0.26)
        let valueColor = colorScheme == .dark
            ? tone.mix(with: .white, by: 0.10)
            : tone.mix(with: .black, by: 0.08)

        VStack(spacing: AmgiSpacing.xs) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .amgiFont(size: 10, weight: .semibold, relativeTo: .caption2)
                    .foregroundStyle(tone)
                Text(eyebrow.uppercased(with: locale))
                    .amgiFont(size: 10, weight: .semibold, tracking: 0.4, relativeTo: .caption2)
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(height: 14)

            Group {
                if let numericTransitionValue {
                    Text(value)
                        .contentTransition(.numericText(value: numericTransitionValue))
                } else {
                    Text(value)
                }
            }
            .amgiFont(size: 22, weight: .bold, tracking: -0.3, relativeTo: .title3)
            .monospacedDigit()
            .foregroundStyle(valueColor)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, AmgiSpacing.md)
        .padding(.horizontal, AmgiSpacing.xs)
        .background {
            ZStack {
                palette.surfaceElevated
                tintWash
            }
            .clipShape(shape)
        }
        .overlay(shape.strokeBorder(borderColor, lineWidth: 0.5))
        .amgiChromeShadow(
            shape,
            radius: palette.shadows.sm.radius,
            x: palette.shadows.sm.dx,
            y: palette.shadows.sm.dy,
            opacity: palette.shadows.sm.opacity
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(eyebrow), \(value)")
    }
}

// MARK: - Rating Breakdown & Session Highlights Card (AmgiCard)

/// Unified `AmgiCard` combining the 4-colour rating distribution (built on
/// `DeckDetailTile`'s hairline-divided column pattern) with colour-tinted
/// highlight chips for graduated cards, best streak, and pace.
private struct SessionDetailsCard: View {
    let breakdown: SessionRatingBreakdown?
    let graduatedToday: Int
    let bestStreak: Int
    let averageSecondsPerCard: Double?

    @Environment(\.palette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale

    private var hasHighlights: Bool {
        graduatedToday > 0 || bestStreak >= 3 || averageSecondsPerCard != nil
    }

    var body: some View {
        AmgiCard(
            background: .surfaceElevated,
            shadow: palette.shadows.sm,
            cornerRadius: AmgiRadius.hero,
            contentInsets: EdgeInsets(
                top: AmgiSpacing.lg,
                leading: AmgiSpacing.lg,
                bottom: AmgiSpacing.lg,
                trailing: AmgiSpacing.lg
            )
        ) {
            VStack(spacing: AmgiSpacing.md) {
                if let breakdown {
                    ratingSection(breakdown)
                }

                if breakdown != nil && hasHighlights {
                    Rectangle()
                        .fill(palette.separator)
                        .frame(height: 0.5)
                }

                if hasHighlights {
                    highlightsStrip
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func ratingSection(_ breakdown: SessionRatingBreakdown) -> some View {
        let entries: [(label: String, count: Int, color: Color)] = [
            (AmgiL10n.text("Again", locale: locale), breakdown.again, palette.cardStateRelearn),
            (AmgiL10n.text("Hard", locale: locale), breakdown.hard, palette.cardStateLearning),
            (AmgiL10n.text("Good", locale: locale), breakdown.good, palette.cardStateReview),
            (AmgiL10n.text("Easy", locale: locale), breakdown.easy, palette.cardStateNew),
        ]

        return VStack(spacing: AmgiSpacing.md) {
            // Sleek 4-colour proportional bar.
            GeometryReader { proxy in
                let active = entries.filter { $0.count > 0 }
                let gap: CGFloat = 3
                let usable = max(0, proxy.size.width - gap * CGFloat(max(0, active.count - 1)))
                HStack(spacing: gap) {
                    ForEach(Array(active.enumerated()), id: \.offset) { _, entry in
                        let fraction = CGFloat(entry.count) / CGFloat(max(1, breakdown.total))
                        Capsule(style: .continuous)
                            .fill(entry.color)
                            .frame(width: max(6, usable * fraction))
                    }
                }
            }
            .frame(height: 8)
            .accessibilityHidden(true)

            // DeckDetailTile-style equal columns with 0.5pt hairline dividers.
            HStack(spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                    if index > 0 {
                        Rectangle()
                            .fill(palette.separator)
                            .frame(width: 0.5)
                            .padding(.vertical, 4)
                    }
                    ratingColumn(label: entry.label, count: entry.count, color: entry.color)
                }
            }
        }
    }

    private func ratingColumn(label: String, count: Int, color: Color) -> some View {
        let isZero = count == 0
        let ink = colorScheme == .dark
            ? color.mix(with: .white, by: 0.10)
            : color.mix(with: .black, by: 0.08)
        return VStack(spacing: 3) {
            HStack(spacing: 4) {
                Circle()
                    .fill(isZero ? palette.separator : color)
                    .frame(width: 6, height: 6)
                Text(label.uppercased(with: locale))
                    .amgiFont(size: 10, weight: .semibold, tracking: 0.35, relativeTo: .caption2)
                    .foregroundStyle(isZero ? palette.textTertiary : palette.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Text("\(count)")
                .amgiFont(size: 20, weight: .bold, relativeTo: .title3)
                .monospacedDigit()
                .foregroundStyle(isZero ? palette.textTertiary : ink)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label), \(count)")
    }

    private var highlightsStrip: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AmgiSpacing.sm) {
                graduatedChip
                streakChip
                paceChip
            }
            VStack(spacing: AmgiSpacing.sm) {
                graduatedChip
                if bestStreak >= 3 || averageSecondsPerCard != nil {
                    HStack(spacing: AmgiSpacing.sm) {
                        streakChip
                        paceChip
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var graduatedChip: some View {
        if graduatedToday > 0 {
            let label = graduatedToday == 1
                ? AmgiL10n.text("1 card graduated today", locale: locale)
                : AmgiL10n.format("%lld cards graduated today", [graduatedToday], locale: locale)
            highlightChip(icon: "leaf.fill", text: label, tone: palette.cardStateMature)
        }
    }

    @ViewBuilder
    private var streakChip: some View {
        if bestStreak >= 3 {
            let label = AmgiL10n.format("%lld in a row", [bestStreak], locale: locale)
            highlightChip(icon: "flame.fill", text: label, tone: palette.warning)
        }
    }

    @ViewBuilder
    private var paceChip: some View {
        if let pace = averageSecondsPerCard {
            let label = AmgiL10n.format("%.1f s/card", [pace], locale: locale)
            highlightChip(icon: "bolt.fill", text: label, tone: palette.accent)
        }
    }

    private func highlightChip(icon: String, text: String, tone: Color) -> some View {
        let ink = colorScheme == .dark
            ? tone.mix(with: .white, by: 0.14)
            : tone.mix(with: .black, by: 0.12)
        return HStack(spacing: 5) {
            Image(systemName: icon)
                .amgiFont(size: 11, weight: .semibold, relativeTo: .caption)
                .foregroundStyle(tone)
            Text(text)
                .amgiFont(.captionBold, .monospacedDigits)
                .foregroundStyle(ink)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, AmgiSpacing.md)
        .padding(.vertical, 6)
        .background(
            tone.opacity(colorScheme == .dark ? 0.15 : 0.09),
            in: Capsule(style: .continuous)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(tone.opacity(colorScheme == .dark ? 0.30 : 0.22), lineWidth: 0.5)
        )
    }
}

// MARK: - Staggered Reveal Helper

private struct StageRevealModifier: ViewModifier {
    let visible: Bool

    func body(content: Content) -> some View {
        content
            .opacity(visible ? 1 : 0)
            .scaleEffect(visible ? 1 : 0.96)
            .offset(y: visible ? 0 : 10)
            .animation(AmgiMotion.standard, value: visible)
    }
}

// MARK: - Previews

#if DEBUG
#Preview("Session complete — Vivid Light") {
    SessionDoneContent(
        title: "Korean Vocab",
        subtitle: "Nothing left in this deck.",
        reviewed: 24,
        accuracyPercent: 92,
        timeLabel: "3m 12s",
        graduatedToday: 18,
        bestStreak: 11,
        averageSecondsPerCard: 8.0,
        ratingBreakdown: SessionRatingBreakdown(again: 2, hard: 3, good: 14, easy: 5),
        onDone: {}
    )
    .environment(\.palette, .vividLight)
}

#Preview("Session complete — Vivid Dark") {
    SessionDoneContent(
        title: "Done for today",
        subtitle: "Nothing left across your decks.",
        reviewed: 42,
        accuracyPercent: 88,
        timeLabel: "5m 40s",
        graduatedToday: 31,
        bestStreak: 16,
        averageSecondsPerCard: 8.1,
        ratingBreakdown: SessionRatingBreakdown(again: 5, hard: 6, good: 23, easy: 8),
        onDone: {}
    )
    .environment(\.palette, .vividDark)
    .environment(\.colorScheme, .dark)
}

#Preview("Session complete — Sepia") {
    SessionDoneContent(
        title: "Japanese Kanji",
        subtitle: "Nothing left in this deck.",
        reviewed: 15,
        accuracyPercent: 73,
        timeLabel: "2m 05s",
        graduatedToday: 12,
        bestStreak: 6,
        averageSecondsPerCard: 8.3,
        ratingBreakdown: SessionRatingBreakdown(again: 4, hard: 3, good: 6, easy: 2),
        onDone: {}
    )
    .environment(\.palette, .sepiaLight)
}
#endif
