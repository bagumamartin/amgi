public import AppIntents
import AmgiTheme
import Foundation
import SwiftUI

// MARK: - Due count snippet

/// Snippet shown with `DueCountIntent`'s result: a compact due-count card.
public struct DueCountSnippetIntent: SnippetIntent {
    public static let title: LocalizedStringResource = "Due Count"
    public static let isDiscoverable = false

    public init() {}

    @Parameter(title: "Due")
    public var due: Int

    @Parameter(title: "New")
    public var newCount: Int

    @Parameter(title: "Learning")
    public var learnCount: Int

    @Parameter(title: "Review")
    public var reviewCount: Int

    @Parameter(title: "Deck", default: nil)
    public var deckName: String?

    public init(
        due: Int,
        newCount: Int,
        learnCount: Int,
        reviewCount: Int,
        deckName: String? = nil
    ) {
        self.due = due
        self.newCount = newCount
        self.learnCount = learnCount
        self.reviewCount = reviewCount
        self.deckName = deckName
    }

    public func perform() async throws -> some ShowsSnippetView {
        .result(view: DueCountSnippetView(
            due: due,
            newCount: newCount,
            learnCount: learnCount,
            reviewCount: reviewCount,
            deckName: deckName
        ))
    }
}

/// Snippet shown with `DeckStatsIntent`'s result — same card, named after
/// the deck when one was asked for.
public struct DeckStatsSnippetIntent: SnippetIntent {
    public static let title: LocalizedStringResource = "Deck Stats"
    public static let isDiscoverable = false

    public init() {}

    @Parameter(title: "Due")
    public var due: Int

    @Parameter(title: "New")
    public var newCount: Int

    @Parameter(title: "Learning")
    public var learnCount: Int

    @Parameter(title: "Review")
    public var reviewCount: Int

    @Parameter(title: "Deck", default: nil)
    public var deckName: String?

    public init(
        due: Int,
        newCount: Int,
        learnCount: Int,
        reviewCount: Int,
        deckName: String? = nil
    ) {
        self.due = due
        self.newCount = newCount
        self.learnCount = learnCount
        self.reviewCount = reviewCount
        self.deckName = deckName
    }

    public func perform() async throws -> some ShowsSnippetView {
        .result(view: DueCountSnippetView(
            due: due,
            newCount: newCount,
            learnCount: learnCount,
            reviewCount: reviewCount,
            deckName: deckName
        ))
    }
}

// MARK: - Snippet view

struct DueCountSnippetView: View {
    @Environment(\.palette) private var palette

    let due: Int
    let newCount: Int
    let learnCount: Int
    let reviewCount: Int
    let deckName: String?

    var body: some View {
        VStack(alignment: .leading, spacing: AmgiSpacing.md) {
            HStack(spacing: AmgiSpacing.xs) {
                Image(systemName: "rectangle.stack.fill")
                    .foregroundStyle(palette.accent)
                Text(deckName ?? "Due today")
                    .amgiFont(.bodyEmphasis)
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
            }
            HStack(spacing: AmgiSpacing.xl) {
                snippetStat(value: due, label: "Due", color: palette.textPrimary)
                snippetStat(value: newCount, label: "New", color: palette.cardStateNew)
                snippetStat(value: learnCount, label: "Learning", color: palette.cardStateLearning)
                snippetStat(value: reviewCount, label: "Review", color: palette.cardStateReview)
            }
        }
        .padding(AmgiSpacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: AmgiRadius.inset, style: .continuous))
    }

    private func snippetStat(value: Int, label: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: AmgiSpacing.xxs) {
            Text("\(value)")
                .amgiFont(.cardTitle)
                .foregroundStyle(color)
            Text(label)
                .amgiFont(.micro)
                .foregroundStyle(palette.textSecondary)
        }
    }
}
