import SwiftUI
import AmgiCardWeb
import AmgiTheme
import AmgiUI
import AmgiAppCore
import AmgiAppShared
import AnkiClients
import AppIntents
import AnkiKit
import Dependencies
import BrowseFeature
import TemplatesFeature
import Sharing
import AmgiReviewCore
import SwiftUINavigation

// MARK: - Content

/// Pure render surface for a review session: the card/finished views,
/// toolbar, and edit/lookup sheets. Takes the session read-only plus pref
/// values and sheet bindings — no lifecycle, so a `#Preview` renders it
/// with a stub session and no backend.
struct ReviewContent: View {
    let session: ReviewSession
    let showRemainingDays: Bool
    let autoMatchCardBackground: Bool
    let openLinksExternally: Bool
    let cardContentAlignment: String
    let tapLookup: Bool
    let showNextReviewTime: Bool
    @Binding var destination: ReviewDestination?
    let onDismiss: () -> Void
    /// Opens the assistant about the current card; `nil` hides the button.
    var onAskAI: (() -> Void)? = nil

    @Environment(\.palette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// Supplied by the app root — see `EnvironmentValues.lookupPopup`. Keeping
    /// the popup itself out of this target is what keeps it off the Cxx chain.
    @Environment(\.lookupPopup) private var lookupPopup
    @Shared(.reviewShortcuts) private var reviewShortcuts: [String: ReviewShortcut] = [:]
    // Stable-identity focused value — see `ReviewActions`. Created once per
    // screen; closures rebound in `onAppear` (all captures are stable
    // references, so rebinding once is sufficient).
    @State private var reviewActions = ReviewActions()
    @State private var cardActions = CardContextMenuModel()
    @State private var confirmDeleteNote = false
    @State private var showRenderModeSheet = false
    @State private var showSessionInspector = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if showRemainingDays && session.startError == nil && !session.isFinished && !session.isWaitingForLearning {
                    DailyProgressBar(
                        completedToday: session.dailyCompletedToday,
                        remainingToday: session.dailyRemainingToday,
                        remainingCounts: session.remainingCounts
                    ) {
                        ReviewContextDots(session: session)
                    }
                }

                if let startError = session.startError {
                    startFailureView(startError)
                } else if session.isWaitingForLearning {
                    waitingForLearningView
                } else if session.isFinished {
                    let counts = session.sessionRatingCounts
                    ReviewCelebrationCard(
                        deckName: session.deckName,
                        sessionStats: session.sessionStats,
                        dailyCompletedToday: session.dailyCompletedToday,
                        bestSessionStreak: session.bestSessionStreak,
                        ratingBreakdown: SessionRatingBreakdown(
                            again: counts.again,
                            hard: counts.hard,
                            good: counts.good,
                            easy: counts.easy
                        ),
                        onDismiss: onDismiss
                    )
                } else {
                    ReviewCardArea(
                        session: session,
                        openLinksExternally: openLinksExternally,
                        cardContentAlignment: cardContentAlignment,
                        tapLookup: tapLookup,
                        showNextReviewTime: showNextReviewTime,
                        lookupQuery: lookupQuery,
                        showRenderModeSheet: $showRenderModeSheet,
                        onAskAI: onAskAI
                    )
                }
            }
            .frame(maxWidth: ReviewLayoutMetrics.contentMaxWidth)
            .frame(maxWidth: .infinity)
            #if os(iOS)
            // The keyboard is the assistant's, not the card's: the rating
            // buttons stay where they are under it instead of riding up.
            // Inside the stack, because NavigationStack hosts its content in
            // its own controller, which does its own keyboard avoidance and
            // ignores a modifier outside it. The assistant's prompt bar and
            // panel wrap this view from outside and still clear the keys. A
            // typed-answer card keeps the default so its field stays visible.
            .ignoresSafeArea(session.requiresTypedAnswerInput ? [] : .keyboard, edges: .bottom)
            #endif
            // Publishes the current card's note as the on-screen entity so
            // Siri / Apple Intelligence can act on what is on screen. Nil
            // (no annotation) while note titles are not exposed.
            .appEntityIdentifierIfAvailable(noteEntityIdentifier(for: session.currentNote))
            // The review chrome (progress strip, card well, answer-button
            // region) sits on the same background as the navigation bar
            // above it. When auto-matching that's the card's own chrome
            // colour; otherwise the theme palette.
            .background(autoMatchCardBackground ? session.cardChromeColor : palette.background)
            .environment(\.palette, contentPalette)
            .modifier(ReviewHardwareKeyModifier(
                session: session,
                reviewShortcuts: reviewShortcuts,
                perform: performReviewShortcut
            ))
            #if os(iOS)
            .overlay { iOSShortcutOverlay }
            #endif
            #if os(macOS)
            // Stable reference: writing the same instance every render is a
            // no-op for change detection (see `ReviewActions`). Allocated
            // inline here would loop the scene at hundreds of body evals/sec.
            .focusedSceneValue(reviewActions)
            #endif
            // Haptics fire on the causal event, not on its consequences: the
            // rating tap itself, and the undo actually landing. `.again` gets
            // a firmer tap than the other three — it's the one answer that
            // costs the user something, and matching the feedback's character
            // to the action is the point.
            .sensoryFeedback(trigger: session.answerTapCount) { _, _ in
                session.tappedRating == .again
                    ? .impact(weight: .medium)
                    : .impact(weight: .light)
            }
            .sensoryFeedback(.success, trigger: session.undoneCount)
            .sensoryFeedback(trigger: session.isFinished) { _, finished in
                finished ? .success : nil
            }
            .onChange(of: session.graduationPulse) { _, _ in
                // Graduation-only haptic (Duolingo-style sustained tap for a
                // card pushed past today). Kept separate from the answer-tap
                // feedback above so only graduating answers trigger it.
                #if os(iOS)
                GraduationHaptics.play()
                #endif
            }
            .onAppear {
                #if os(macOS)
                activateReviewActions()
                #endif
            }
            .onChange(of: session.canUndo) { _, _ in
                #if os(macOS)
                reviewActions.updateAvailability(canUndo: session.canUndo, canRedo: session.canRedo)
                #endif
            }
            .onChange(of: session.canRedo) { _, _ in
                #if os(macOS)
                reviewActions.updateAvailability(canUndo: session.canUndo, canRedo: session.canRedo)
                #endif
            }
            .onChange(of: horizontalSizeClass) { _, sizeClass in
                #if os(iOS)
                if sizeClass != .regular { showSessionInspector = false }
                #endif
            }
            .onDisappear {
                #if os(macOS)
                reviewActions.deactivate()
                #endif
            }
            .navigationBarTitleDisplayMode(.inline)
            #if os(macOS)
            .navigationTitle(navigationBreadcrumb)
            #endif
            .toolbar { reviewToolbar }
            .cardActionPresentations(
                model: cardActions,
                cardId: session.currentCardId,
                noteId: session.currentNote?.id,
                confirmDeleteNote: $confirmDeleteNote
            )
            #if os(iOS)
            .toolbarBackground(
                autoMatchCardBackground ? session.cardChromeColor : Color.clear,
                for: .navigationBar
            )
            .toolbarBackground(
                autoMatchCardBackground ? .visible : .automatic,
                for: .navigationBar
            )
            .toolbarColorScheme(
                autoMatchCardBackground && cardChromeIsResolved
                    ? (session.cardChromeIsDark ? .dark : .light)
                    : colorScheme,
                for: .navigationBar
            )
            #endif
            .sheet(item: $destination.editNote) { note in
                NavigationStack {
                    NoteEditorView(note: note, deckID: session.deckId) {
                        Task { await session.refreshAfterEdit() }
                    }
                }
                .amgiSheetSize(.large)
            }
            .sheet(item: $destination.editTemplate) { target in
                NavigationStack {
                    TemplateEditorView(
                        notetypeId: target.notetypeId,
                        initialTemplateIndex: target.ordinal,
                        mode: .currentCard,
                        onSaved: { await session.refreshAfterEdit() }
                    )
                }
                .amgiSheetSize(.large)
            }
            .sheet(isPresented: Binding($destination.lookup)) {
                if let lookupPopup {
                    lookupPopup.popup(query: lookupQuery.wrappedValue ?? "") {
                        destination = nil
                    }
                    .amgiSheetSize(.form)
                }
            }
        }
        .inspector(isPresented: $showSessionInspector) {
            ReviewSessionInspector(session: session)
                .inspectorColumnWidth(min: 220, ideal: 270, max: 320)
        }
        #if os(iOS)
        // And the stack itself, so its frame isn't cut short above the keys
        // by the containers around it (see the matching modifier inside).
        .ignoresSafeArea(session.requiresTypedAnswerInput ? [] : .keyboard, edges: .bottom)
        #endif
    }

    /// `ReviewCardArea` drives lookup from a tap on the card and knows nothing
    /// about the destination enum, so it keeps a plain `String?`. Hand-rolled
    /// rather than `$destination.lookup`, because a case-path binding refuses
    /// writes while a *different* case is active — including the nil→lookup
    /// write that opens the popup in the first place.
    private var lookupQuery: Binding<String?> {
        Binding(
            get: { if case .lookup(let text) = destination { return text }; return nil },
            set: { destination = $0.map(ReviewDestination.lookup) }
        )
    }

    // MARK: - Focused review commands

    #if os(macOS)
    private func activateReviewActions() {
        reviewActions.activate(
            canUndo: session.canUndo,
            canRedo: session.canRedo,
            undo: { session.undo() },
            redo: { session.redo() },
            editNote: {
                destination = session.currentNote.map(ReviewDestination.editNote)
            },
            lookup: { destination = .lookup("") },
            replayAudio: {
                if session.isAudioPlaying {
                    session.bumpStopAudioRequest()
                } else {
                    session.bumpReplayRequest()
                }
            }
        )
    }
    #endif

    // MARK: - Progress

    @ToolbarContentBuilder
    private var reviewToolbar: some ToolbarContent {
        #if !os(macOS)
        ToolbarItem(placement: .topBarLeading) {
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
            }
            .accessibilityLabel(L10n.text("Close"))
        }
        #endif
        #if os(iOS)
        // Principal is the leftover strip between Close and the trailing
        // capsule. Leading-align the title inside it so it uses that gap
        // instead of shrinking to a stub in the leading cluster. Hide the
        // glass so it doesn't sit in a second pill.
        if #available(iOS 26.0, *) {
            ToolbarItem(placement: .principal) {
                reviewTitleBlock
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .principal) {
                reviewTitleBlock
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        #endif
        // Undo · Redo · Edit share one glass capsule. The Menu is a separate
        // toolbar item so iOS 26 cannot fold it into the system overflow
        // chevron (that was the nested-ellipsis: tap … to get another …).
        // Only visible when actively reviewing cards.
        if !session.isFinished && !session.isWaitingForLearning {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    session.undo()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .disabled(!session.canUndo)
                .accessibilityLabel(session.canUndo ? L10n.text("Undo") : L10n.text("Nothing to undo"))

                Button {
                    session.redo()
                } label: {
                    Image(systemName: "arrow.uturn.forward")
                }
                .disabled(!session.canRedo)
                .accessibilityLabel(session.canRedo ? L10n.text("Redo") : L10n.text("Nothing to redo"))

                Button {
                    destination = session.currentNote.map(ReviewDestination.editNote)
                } label: {
                    Image(systemName: "pencil")
                }
                .disabled(session.currentNote == nil)
                .accessibilityLabel(L10n.text("Edit Note"))
            }
            ToolbarItem(placement: .topBarTrailing) {
                cardActionsMenu
            }
        }
        if supportsSessionInspector {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showSessionInspector.toggle()
                } label: {
                    Image(systemName: "sidebar.trailing")
                }
                .accessibilityLabel(showSessionInspector ? L10n.text("Hide Session Inspector") : L10n.text("Show Session Inspector"))
            }
        }
    }

    private var supportsSessionInspector: Bool {
        #if os(macOS)
        true
        #else
        horizontalSizeClass == .regular
        #endif
    }

    /// Parent path in the large font, leaf deck below it in the small one.
    /// Top-level decks (no parent) render the leaf alone at full size.
    private var reviewTitleBlock: some View {
        VStack(alignment: .leading, spacing: 1) {
            if !deckSubtitle.isEmpty {
                Text(deckSubtitle)
                    .amgiFont(.bodyEmphasis)
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            Text(deckTitle)
                .amgiFont(deckSubtitle.isEmpty ? .bodyEmphasis : .micro)
                .foregroundStyle(deckSubtitle.isEmpty ? palette.textPrimary : palette.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityTitle)
    }

    private var accessibilityTitle: String {
        if session.isAllDecksScope {
            return session.activeDeckName.isEmpty
                ? L10n.text("All decks")
                : "\(L10n.text("All decks")), \(session.activeDeckName.replacingOccurrences(of: "::", with: ", "))"
        }
        return session.deckName.replacingOccurrences(of: "::", with: ", ")
    }

    /// Leaf deck name with the parent path stripped.
    private var deckTitle: String {
        if session.isAllDecksScope {
            return session.activeDeckName.isEmpty
                ? L10n.text("All decks")
                : session.activeDeckName.components(separatedBy: "::").last?.trimmingCharacters(in: .whitespaces) ?? session.activeDeckName
        }
        return session.deckName.components(separatedBy: "::").last?.trimmingCharacters(in: .whitespaces) ?? session.deckName
    }

    /// Parent path of the current deck. Empty for top-level decks.
    private var deckSubtitle: String {
        if session.isAllDecksScope {
            guard !session.activeDeckName.isEmpty else { return "" }
            let parts = session.activeDeckName.components(separatedBy: "::")
            if parts.count > 1 {
                return L10n.text("All decks") + " › " + parts.dropLast().joined(separator: " - ")
            }
            return L10n.text("All decks")
        }
        let parts = session.deckName.components(separatedBy: "::")
        guard parts.count > 1 else { return "" }
        return parts.dropLast().joined(separator: " - ")
    }

    /// "Parent::Child" as "Parent › Child" for the macOS window title.
    private var navigationBreadcrumb: String {
        if session.isAllDecksScope {
            if session.activeDeckName.isEmpty {
                return L10n.text("All decks")
            }
            let active = session.activeDeckName
                .components(separatedBy: "::")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .joined(separator: " › ")
            return "\(L10n.text("All decks")) › \(active)"
        }
        return session.deckName
            .components(separatedBy: "::")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: " › ")
    }

    /// The card renderer has reported a real chrome background. WebKit cards
    /// report via JS; native cards don't, so this stays `false` for them and
    /// the chrome falls back to the system appearance.
    private var cardChromeIsResolved: Bool {
        session.cardChromeColor != .clear
    }

    /// Palette for the review content. When auto-matching the card's
    /// background, the chrome must resolve light/dark against the *card*
    /// (not the system appearance) — otherwise dark-mode text lands on a
    /// light card, or vice-versa, and becomes unreadable. This mirrors the
    /// toolbar's `toolbarColorScheme` behaviour for the body below it.
    private var contentPalette: Palette {
        guard autoMatchCardBackground, cardChromeIsResolved else { return palette }
        return ThemeManager.shared.palette(forExplicitScheme: session.cardChromeIsDark ? .dark : .light)
    }

    // MARK: - Keyboard shortcuts (iOS)

    #if os(iOS)
    /// Zero-size overlay so Magic Keyboard shortcuts register even while
    /// the overflow Menu's buttons are unmounted.
    private var iOSShortcutOverlay: some View {
        reviewKeyboardShortcuts
            .frame(width: 1, height: 1)
            .clipped()
            .accessibilityHidden(true)
    }
    #endif

    /// Hidden buttons that register hardware-keyboard shortcuts on iOS/iPadOS.
    /// The on-screen actions live inside the overflow `Menu`, whose buttons are
    /// only materialized once the menu opens — so they never register their
    /// `.keyboardShortcut` equivalents. One explicitly identified button per
    /// action stays mounted for the screen lifetime, giving Magic Keyboard and
    /// Bluetooth keyboard users a stable path (including ⌘⇧Z Redo).
    @ViewBuilder
    private var reviewKeyboardShortcuts: some View {
        ZStack {
            ForEach(ReviewShortcutAction.allCases) { action in
                Button(action.title) {
                    performReviewShortcut(action)
                }
                .id("review-shortcut-registration-\(action.rawValue)")
                .keyboardShortcut(
                    shortcut(action).keyEquivalent,
                    modifiers: shortcut(action).modifiers
                )
                .disabled(!shortcutActionEnabled(action))
            }
        }
        // Zero-sized views can be discarded by layout in some toolbar/overlay
        // passes. A one-point, fully clipped, non-interactive host remains in
        // the hierarchy long enough for every key equivalent to register.
        .frame(width: 1, height: 1)
        .clipped()
        .opacity(0.001)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func shortcut(_ action: ReviewShortcutAction) -> ReviewShortcut {
        ReviewShortcutAction.resolvedShortcut(for: action, in: reviewShortcuts)
    }

    private func shortcutActionEnabled(_ action: ReviewShortcutAction) -> Bool {
        guard !session.isAdvancing, !session.isFinished, !session.isWaitingForLearning else {
            return false
        }
        switch action {
        case .undo:
            return session.canUndo
        case .redo:
            return session.canRedo
        case .editNote:
            return session.currentNote != nil
        case .replayAudio:
            return session.currentNote != nil
        case .revealAnswer:
            return session.currentCardId != nil && !session.showAnswer && !session.requiresTypedAnswerInput
        case .repeatLastRating, .rateAgain, .rateHard, .rateGood, .rateEasy:
            return session.showAnswer
        case .lookup:
            return true
        }
    }

    private func performReviewShortcut(_ action: ReviewShortcutAction) {
        switch action {
        case .undo:
            session.undo()
        case .redo:
            session.redo()
        case .editNote:
            destination = session.currentNote.map(ReviewDestination.editNote)
        case .lookup:
            destination = .lookup("")
        case .replayAudio:
            if session.isAudioPlaying {
                session.bumpStopAudioRequest()
            } else {
                session.bumpReplayRequest()
            }
        case .revealAnswer:
            session.revealAnswer()
        case .repeatLastRating:
            guard !session.requiresTypedAnswerInput else { return }
            session.answerWithLastRating()
        case .rateAgain:
            session.answer(rating: .again)
        case .rateHard:
            session.answer(rating: .hard)
        case .rateGood:
            session.answer(rating: .good)
        case .rateEasy:
            session.answer(rating: .easy)
        }
    }

    // MARK: - Card actions

    /// Overflow for the less-used review actions. Undo and Edit Note live on
    /// the toolbar, so this menu starts at Edit Template / Look Up.
    @ViewBuilder
    private var cardActionsMenu: some View {
        Menu {
            if let cardId = session.currentCardId {
                CardFlagPicker(model: cardActions, cardId: cardId)
            }

            Section {
                Button {
                    destination = session.currentTemplateTarget.map(ReviewDestination.editTemplate)
                } label: {
                    Label(L10n.text("Edit Template"), systemImage: "square.and.pencil")
                }
                .disabled(session.currentTemplateTarget == nil)

                Button {
                    // Empty initial query opens the popup focused for typing.
                    // Future enhancement: forward CardWebView text-selection so
                    // the query is pre-populated.
                    destination = .lookup("")
                } label: {
                    Label(L10n.text("Look Up"), systemImage: "character.book.closed")
                }

                Button {
                    if session.isAudioPlaying {
                        session.bumpStopAudioRequest()
                    } else {
                        session.bumpReplayRequest()
                    }
                } label: {
                    Label(
                        session.isAudioPlaying ? L10n.text("Stop Audio") : L10n.text("Replay Audio"),
                        systemImage: session.isAudioPlaying ? "pause.circle" : "play.circle"
                    )
                }
                .disabled(session.currentNote == nil)
            }

            Section {
                Button {
                    showRenderModeSheet = true
                } label: {
                    Label(L10n.text("Card Rendering"), systemImage: "paintbrush")
                }
            }

            if let cardId = session.currentCardId {
                CardActionSections(
                    model: cardActions,
                    cardId: cardId,
                    noteId: session.currentNote?.id,
                    confirmDeleteNote: $confirmDeleteNote
                )
            }
        } label: {
            Image(systemName: "ellipsis")
                .foregroundStyle(
                    cardActions.currentFlag == 0
                        ? palette.textPrimary
                        : CardFlag.color(cardActions.currentFlag)
                )
        }
        .tint(cardActions.currentFlag == 0 ? palette.textPrimary : CardFlag.color(cardActions.currentFlag))
        .accessibilityLabel(L10n.text("Card actions"))
    }

    /// Distinct from `finishedView`. A failed `start()` used to land on the
    /// congratulations surface — green checkmark, "You've reviewed 0 cards",
    /// success haptic — which reported a backend failure as a completed deck.
    private func startFailureView(_ message: String) -> some View {
        ContentUnavailableView {
            Label(L10n.text("Couldn\u{2019}t Start Reviewing"), systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button(L10n.text("Try again")) { session.start() }
                .buttonStyle(AmgiPrimaryButtonStyle())
        }
    }

    private var waitingForLearningView: some View {
        ScrollView {
            SessionCoolingCard(
                count: session.waitingLearningCount,
                onWait: onDismiss,
                onDoNow: { session.reviewAhead() },
                onCheckReady: { session.checkWaitingQueue() }
            )
            .padding(.horizontal, AmgiSpacing.lg)
            .padding(.vertical, AmgiSpacing.xl)
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
        }
        .amgiScreenCanvas()
    }
}

// MARK: - Previews

#if DEBUG
#Preview("Question") {
    ReviewContent(
        session: .preview(showAnswer: false),
        showRemainingDays: true,
        autoMatchCardBackground: false,
        openLinksExternally: true,
        cardContentAlignment: CardWebViewContentAlignment.center.rawValue,
        tapLookup: true,
        showNextReviewTime: true,
        destination: .constant(nil),
        onDismiss: {}
    )
}

#Preview("Answer") {
    ReviewContent(
        session: .preview(showAnswer: true),
        showRemainingDays: true,
        autoMatchCardBackground: false,
        openLinksExternally: true,
        cardContentAlignment: CardWebViewContentAlignment.center.rawValue,
        tapLookup: true,
        showNextReviewTime: true,
        destination: .constant(nil),
        onDismiss: {}
    )
}

#Preview("Finished") {
    ReviewContent(
        session: .preview(isFinished: true),
        showRemainingDays: true,
        autoMatchCardBackground: false,
        openLinksExternally: true,
        cardContentAlignment: CardWebViewContentAlignment.center.rawValue,
        tapLookup: true,
        showNextReviewTime: true,
        destination: .constant(nil),
        onDismiss: {}
    )
}
#endif

/// Hardware keys land here even when a rating button isn't the first
/// responder. `.repeat` of Space/arrows is consumed so a held key can't
/// flash through the deck; ⌘Z still repeats.
private struct ReviewHardwareKeyModifier: ViewModifier {
    let session: ReviewSession
    let reviewShortcuts: [String: ReviewShortcut]
    let perform: (ReviewShortcutAction) -> Void
    @FocusState private var reviewKeysActive: Bool

    func body(content: Content) -> some View {
        content
            .focusable()
            .focusEffectDisabled()
            .focused($reviewKeysActive)
            .onAppear { reviewKeysActive = true }
            .onChange(of: session.currentCardId) { _, _ in
                if !session.requiresTypedAnswerInput || session.showAnswer {
                    reviewKeysActive = true
                }
            }
            .onKeyPress { press in
                ReviewKeyDispatch.handle(
                    press,
                    bindings: reviewShortcuts,
                    isTypedAnswerEditing: session.requiresTypedAnswerInput && !session.showAnswer,
                    showAnswer: session.showAnswer,
                    perform: perform
                )
            }
    }
}
