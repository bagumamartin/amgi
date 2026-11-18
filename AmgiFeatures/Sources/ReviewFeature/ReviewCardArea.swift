import SwiftUI
import AmgiCardWeb
import AmgiTheme
import AmgiUI
import AmgiAppCore
import AmgiAppShared
import AnkiClients
import AnkiKit
import Dependencies
import BrowseFeature
import TemplatesFeature
import Sharing
import AmgiReviewCore
import SwiftUINavigation

// MARK: - Card Area

/// The card region of the reviewer: the flip surface and the reveal/rating
/// controls. Extracted from `ReviewContent` so that session mutations it
/// doesn't read (audio-playing toggles, toast, deck counts) skip its body —
/// otherwise every such change re-runs `CardWebView.updateUIView` and its
/// regex HTML processing. Owns the native audio player. The render-mode
/// sheet is presented from the overflow menu, not from in-card chrome.
struct ReviewCardArea: View {
    let session: ReviewSession
    let openLinksExternally: Bool
    let cardContentAlignment: String
    let tapLookup: Bool
    let showNextReviewTime: Bool
    @Binding var lookupQuery: String?
    @Binding var showRenderModeSheet: Bool
    var onAskAI: (() -> Void)? = nil

    @Environment(\.palette) private var palette
    @State private var nativeAudioPlayer = NativeCardAudioPlayer()
    /// Height of the reveal/rating controls, so the assistant button can
    /// float just above them whichever is showing.
    @State private var controlsHeight: CGFloat = 0

    /// Fixed for the collection's lifetime, so it's resolved once into `@State`
    /// rather than re-resolving the dependency on every `cardSurface` call —
    /// which the flip container makes twice per `body` pass.
    @State private var mediaFolder: URL? = {
        @Dependency(\.mediaClient) var mediaClient
        return mediaClient.folderURL()
    }()

    var body: some View {
        if session.currentCardId == nil {
            // No card prepared yet — `start()` is still in its backend round
            // trip. Rendering the normal chrome here meant an empty WKWebView
            // and a dead Show Answer button, with nothing to say the app was
            // working.
            preparingCard
        } else {
            cardContent
        }
    }

    private var preparingCard: some View {
        VStack(spacing: AmgiSpacing.md) {
            Spacer()
            ProgressView()
                .controlSize(.large)
            Text(L10n.text("Preparing cards\u{2026}"))
                .amgiFont(.body)
                .foregroundStyle(palette.textSecondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var cardContent: some View {
        VStack(spacing: 0) {
            cardFlipRegion
            .onChange(of: session.stopAudioRequestID) { _, _ in
                if isNativeMode { nativeAudioPlayer.stop() }
            }
            .onChange(of: session.currentCardId) { _, _ in playNativeAudio() }
            .onChange(of: session.showAnswer) { _, shown in
                if shown { playNativeAudio() }
            }
            .onChange(of: session.replayRequestID) { _, _ in playNativeAudio() }
            .onChange(of: nativeAudioPlayer.isPlaying) { _, playing in
                if isNativeMode { session.updateAudioPlaying(playing) }
            }
            .onAppear {
                if mediaFolder == nil {
                    @Dependency(\.mediaClient) var mediaClient
                    mediaFolder = mediaClient.folderURL()
                }
            }
            .onDisappear { nativeAudioPlayer.stop() }
            .sheet(isPresented: $showRenderModeSheet) { renderModeSheet
                .amgiSheetSize(.compact)
            }

            Spacer()

            VStack(spacing: 0) {
                if session.requiresTypedAnswerInput {
                    TypedAnswerField(session: session)
                }

                // Both controls always take part in layout and only the live
                // one shows, so the region keeps the taller one's height on
                // either side. Otherwise reveal changes `controlsHeight` and
                // the assistant button (and card) jump on every answer.
                ZStack(alignment: .bottom) {
                    answerButtons
                        .inactiveControl(!session.showAnswer)
                    Button {
                        session.revealAnswer()
                    } label: {
                        Text(L10n.text("Show Answer"))
                            .amgiFont(.bodyEmphasis)
                            .frame(maxWidth: .infinity)
                            .padding()
                    }
                    .amgiProminentButtonStyle()
                    .disabled(session.isAdvancing)
                    .padding()
                    .inactiveControl(session.showAnswer)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controlsHeight = $0 }
        }
        .overlay(alignment: .bottomTrailing) {
            if let onAskAI {
                AskAIHeadButton(action: onAskAI)
                    .padding(.trailing, AmgiSpacing.lg)
                    .padding(.bottom, controlsHeight + AmgiSpacing.xs)
            }
        }
    }

    private var isNativeMode: Bool {
        if case .native = session.resolvedMode { return true }
        return false
    }

    /// The reveal region. Native cards get the 3D flip (pure SwiftUI, crisp);
    /// WebView cards swap sides without rotation, because 3D-rotating a live
    /// `WKWebView` rasterizes to a blurred frame mid-flip.
    @ViewBuilder
    private var cardFlipRegion: some View {
        if isNativeMode {
            FlipContainer(showBack: session.showAnswer) { isBack in
                cardSurface(isBack: isBack)
            }
        } else {
            cardSurface(isBack: session.showAnswer)
        }
    }

    private var renderModeSheet: some View {
        RenderModeSheet(
            explainer: renderModeExplainer,
            template: session.currentTemplateTarget,
            templateName: session.templateName,
            onChanged: { session.reresolveCurrentCard() }
        )
    }

    private var renderModeExplainer: String {
        switch session.resolvedMode {
        case .native:
            return L10n.text("rendered natively — passes the simplicity check.")
        case .html:
            let prefs = currentRenderEnginePreferences(
                mid: session.currentNote?.mid,
                ord: Int(session.currentCardOrdinal)
            )
            if (prefs.override ?? prefs.global) == .alwaysHTML {
                return L10n.text("rendered as HTML — selected for this card.")
            }
            return L10n.text("rendered as HTML — uses features the native renderer doesn't support.")
        }
    }

    @ViewBuilder
    private func cardSurface(isBack: Bool) -> some View {
        switch session.resolvedMode {
        case .native(let front, let back):
            let resolvedBack = isBack ? back.resolvingBackAnswerSplit(front: front) : nil
            NativeCardView(
                content: resolvedBack?.content ?? front,
                isAnswerSide: isBack,
                answerStartIndex: resolvedBack?.answerStart,
                mediaFolder: mediaFolder,
                onQuestionCanvasTap: questionCanvasReveal,
                onTextLookup: nativeTextLookup
            )
            .equatable()
        case .html:
            CardWebView(
                html: isBack ? session.backHTML : session.frontHTML,
                cardCSS: session.cardCSS,
                isAnswerSide: isBack,
                cardOrdinal: session.currentCardOrdinal,
                replayRequestID: session.replayRequestID,
                stopAudioRequestID: session.stopAudioRequestID,
                openLinksExternally: openLinksExternally,
                lookupPopupEnabled: tapLookup && !isBack && !session.requiresTypedAnswerInput,
                contentAlignment: CardWebViewContentAlignment(rawValue: cardContentAlignment) ?? .center,
                onAudioStateChange: { playing in session.updateAudioPlaying(playing) },
                onCardBackgroundColorChange: { color, isDark in
                    session.updateCardChrome(color: color, isDark: isDark)
                },
                // No tap-lookup while the typed-answer input is up — the
                // dictionary would hand over the answer to be typed.
                onLookupRequested: tapLookup && !isBack && !session.requiresTypedAnswerInput ? { text, _, _ in
                    if let text, !text.isEmpty { lookupQuery = text }
                } : nil,
                onQuestionCanvasTap: questionCanvasReveal
            )
        }
    }

    private var questionCanvasReveal: (() -> Void)? {
        #if os(iOS) || os(macOS)
        guard !session.showAnswer,
              !session.isAdvancing,
              !session.requiresTypedAnswerInput
        else { return nil }
        return { session.revealAnswer() }
        #else
        return nil
        #endif
    }

    private var nativeTextLookup: ((String) -> Void)? {
        guard tapLookup, !session.showAnswer, !session.requiresTypedAnswerInput else { return nil }
        return { text in
            let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return }
            lookupQuery = query
        }
    }

    private func playNativeAudio() {
        guard case .native(let front, let back) = session.resolvedMode else { return }
        let files = session.showAnswer ? back.audioFiles : front.audioFiles
        guard !files.isEmpty else { return }
        nativeAudioPlayer.play(files: files, mediaFolder: mediaFolder)
    }

    private var answerButtons: some View {
        RatingBar(
            intervals: session.nextIntervals,
            showIntervals: showNextReviewTime,
            isDisabled: session.isAdvancing,
            onRate: { rating in session.answer(rating: rating) }
        )
    }
}

/// Native input for typed-answer (`{{type:}}`) cards. Native rather than an
/// in-card HTML input because WKWebView ignores web keyboard attributes and
/// the predictive bar would offer the answer as a suggestion.
struct TypedAnswerField: View {
    @Bindable var session: ReviewSession
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Type the answer", text: $session.typedAnswer)
            .textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .submitLabel(.done)
            .onSubmit { session.revealAnswer() }
            .focused($focused)
            .padding(.horizontal)
            .onAppear { focused = true }
    }
}

private extension View {
    /// Keeps a control in layout but invisible and inert — disabled too, so
    /// its keyboard shortcuts (the rating bar's 1–4) can't fire while hidden.
    func inactiveControl(_ inactive: Bool) -> some View {
        opacity(inactive ? 0 : 1)
            .disabled(inactive)
            .allowsHitTesting(!inactive)
            .accessibilityHidden(inactive)
    }
}

/// The assistant's way into Review: its head in a glass circle, floating at
/// the trailing edge just above the answer controls.
private struct AskAIHeadButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // Trailing edge, below the card: it watches the card.
            AssistantHead(.idle, gaze: CGPoint(x: -0.6, y: -0.45))
                .frame(width: 34, height: 34)
                .frame(width: 52, height: 52)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .amgiMaterial(.regular, in: Circle(), interactive: true)
        .amgiMaterialElevation(Circle(), radius: 10, y: 4, opacity: 0.12)
        .accessibilityLabel(L10n.text("Ask AI about this card"))
        .accessibilityIdentifier("review.assistant")
    }
}
