import SwiftUI
import AmgiAppCore
import AmgiTheme
import AmgiUI
import AnkiKit
import Sharing

/// R11 rating row: four standard bordered controls tinted per rating, with
/// the next-interval caption as secondary text — the macOS look, on every
/// platform.
struct RatingBar: View {
    let intervals: [Rating: String]
    let showIntervals: Bool
    let isDisabled: Bool
    let onRate: (Rating) -> Void

    @Environment(\.palette) private var palette
    @Shared(.reviewShortcuts) private var reviewShortcuts: [String: ReviewShortcut] = [:]

    var body: some View {
        // Ratings reuse the category-state hues (Again/Hard/Good/Easy ↔
        // relearn/learning/review/new) so the buttons, count dots, badges,
        // rings, and progress fills all speak one palette in every theme.
        HStack(spacing: AmgiSpacing.md) {
            ratingButton(.again, label: L10n.text("Again"), color: palette.cardStateRelearn)
            ratingButton(.hard, label: L10n.text("Hard"), color: palette.cardStateLearning)
            ratingButton(.good, label: L10n.text("Good"), color: palette.cardStateReview)
            ratingButton(.easy, label: L10n.text("Easy"), color: palette.cardStateNew)
        }
        // Four equal actions should remain a single, easy-to-compare group.
        // On wide iPad windows, letting each button claim a quarter of the
        // screen makes the controls look disconnected and increases reach.
        // The cap is larger than every compact width, so iPhone keeps its
        // full-width HIG-friendly layout while iPad centers a comfortable row.
        .padding(.horizontal, AmgiSpacing.lg)
        .padding(.vertical, AmgiSpacing.md)
        #if os(macOS)
        // A four-button group should remain a compact cluster in a very wide
        // window instead of drifting to opposite edges of the display.
        .frame(maxWidth: ReviewLayoutMetrics.macRatingMaxWidth)
        #else
        .frame(maxWidth: ReviewLayoutMetrics.compactRatingMaxWidth)
        #endif
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func ratingButton(_ rating: Rating, label: String, color: Color) -> some View {
        let action = ReviewShortcutAction.ratingAction(for: rating)
        let binding = reviewShortcuts[action.rawValue] ?? action.defaultShortcut
        Button {
            onRate(rating)
        } label: {
            VStack(spacing: 2) {
                Text(label)
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                if showIntervals {
                    Text(intervals[rating] ?? " ")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }
            .padding(.vertical, 2)
            #if os(macOS)
            .frame(minWidth: 84)
            #else
            // Equal shares of the row so four buttons always fit an iPhone,
            // and the HIG 44pt-tall hit target at every Dynamic Type size.
            .frame(maxWidth: .infinity, minHeight: 44)
            #endif
        }
        .buttonStyle(.bordered)
        #if os(macOS)
        .controlSize(.large)
        #else
        // `.large` pads a two-line label to ~73pt on iOS 26, which turns a
        // quarter-width capsule into a blob. `.regular` keeps the Mac
        // proportions: a pill clearly wider than it is tall.
        .controlSize(.regular)
        #endif
        .tint(color)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.4 : 1.0)
        // Fallback when the review surface isn't key-focused. Arrow-key
        // bindings use mapped `.upArrow` equivalents (see ReviewShortcut).
        // iPad still needs `.onKeyPress` — the focus engine swallows arrows
        // before these shortcuts. Duplicate fires are no-ops (`isAdvancing`).
        .keyboardShortcut(binding.keyEquivalent, modifiers: binding.modifiers)
        .accessibilityLabel(ratingAccessibilityLabel(label: label, rating: rating))
        #if os(macOS)
        .help("\(label) (\(binding.displayString))")
        #endif
    }

    private func ratingAccessibilityLabel(label: String, rating: Rating) -> String {
        guard showIntervals else { return label }
        return "\(label), \(L10n.format("next in %@", [intervals[rating] ?? ""]))"
    }
}

#if DEBUG
#Preview("Rating bar") {
    RatingBar(
        intervals: [.again: "<1m", .hard: "8m", .good: "10m", .easy: "4d"],
        showIntervals: true,
        isDisabled: false,
        onRate: { _ in }
    )
}
#endif
