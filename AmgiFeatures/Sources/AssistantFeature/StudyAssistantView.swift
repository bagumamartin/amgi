public import SwiftUI
import AmgiAppCore
import AmgiTheme
import AmgiUI
import ManifoldKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The assistant chat. Presented as a sheet by the scene; the context it is
/// opened with become its context chips and decide its suggestions.
public struct StudyAssistantView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.assistantSceneNavigation) private var sceneNavigation
    @State private var engine: AssistantEngine?
    @State private var loadError: String?
    private let initialPrompt: String?
    private let contexts: [AssistantContext]
    private let onRoute: (@MainActor (AssistantRoute) -> Void)?
    private let onOpenNote: (@MainActor (AssistantCitation) -> Void)?
    private let onClose: (@MainActor () -> Void)?
    private let onNoteSaved: (@MainActor () -> Void)?
    private let externalEngine: Binding<AssistantEngine?>?

    public init(
        initialPrompt: String? = nil, contexts: [AssistantContext] = [.collection],
        onRoute: (@MainActor (AssistantRoute) -> Void)? = nil,
        onOpenNote: (@MainActor (AssistantCitation) -> Void)? = nil,
        onClose: (@MainActor () -> Void)? = nil,
        onNoteSaved: (@MainActor () -> Void)? = nil
    ) {
        self.initialPrompt = initialPrompt; self.contexts = contexts
        self.onRoute = onRoute; self.onOpenNote = onOpenNote; self.onClose = onClose
        self.onNoteSaved = onNoteSaved
        self.externalEngine = nil
    }

    init(
        initialPrompt: String? = nil, contexts: [AssistantContext] = [.collection],
        onRoute: (@MainActor (AssistantRoute) -> Void)? = nil,
        onOpenNote: (@MainActor (AssistantCitation) -> Void)? = nil,
        onClose: (@MainActor () -> Void)? = nil,
        onNoteSaved: (@MainActor () -> Void)? = nil,
        externalEngine: Binding<AssistantEngine?>?
    ) {
        self.initialPrompt = initialPrompt; self.contexts = contexts
        self.onRoute = onRoute; self.onOpenNote = onOpenNote; self.onClose = onClose
        self.onNoteSaved = onNoteSaved
        self.externalEngine = externalEngine
    }

    private var activeEngine: AssistantEngine? {
        externalEngine?.wrappedValue ?? engine
    }

    public var body: some View {
        Group {
            if let activeEngine {
                AssistantChatView(engine: activeEngine, openNote: { citation in
                    activeEngine.stop(); close(); (onOpenNote ?? sceneNavigation.note)(citation)
                }, close: { activeEngine.stop(); close() })
            } else if let loadError {
                ContentUnavailableView("Assistant could not open", systemImage: "exclamationmark.bubble", description: Text(loadError))
                    .overlay(alignment: .topTrailing) { Button("Close", action: close).padding() }
            } else {
                AssistantHead(.sleeping).frame(width: 64, height: 64)
            }
        }
        .task {
            if let existing = externalEngine?.wrappedValue {
                engine = existing
                await existing.updateLiveContext(contexts)
                return
            }
            guard engine == nil else { return }
            do {
                let created = try AssistantEngine(contexts: contexts)
                let routeHandler = onRoute ?? sceneNavigation.route
                let dismissAction = dismiss
                let explicitClose = onClose
                created.toolbox.open = { route in
                    if let explicitClose { explicitClose() } else { dismissAction() }
                    routeHandler(route)
                }
                if let onNoteSaved { created.toolbox.noteSaved = onNoteSaved }
                engine = created
                externalEngine?.wrappedValue = created
                await created.prepare()
                if let initialPrompt, !initialPrompt.isEmpty { created.draft = initialPrompt }
            } catch { loadError = error.localizedDescription }
        }
        .onChange(of: contexts) { _, newContexts in
            guard let activeEngine else { return }
            Task { await activeEngine.updateLiveContext(newContexts) }
        }
        .onDisappear {
            if externalEngine == nil { engine?.stop() }
        }
        .onChange(of: AccountStore.shared.selectionID) { activeEngine?.stop(); close() }
    }

    private func close() { if let onClose { onClose() } else { dismiss() } }
}

// MARK: - Chat

struct AssistantChatView: View {
    @Bindable var engine: AssistantEngine
    let openNote: (AssistantCitation) -> Void
    let close: () -> Void
    @Environment(\.palette) private var palette
    @Environment(\.assistantPanelChrome) private var panelChrome
    @FocusState private var focused: Bool
    @State private var showHistory = false
    @State private var renaming: ChatSession?
    @State private var newTitle = ""
    @State private var previewSource: AssistantSource?
    @State private var showContextPicker = false
    @State private var showConnections = false
    /// The turn sent in this sitting. It is scrolled to the top on send and
    /// given the viewport's height, so the reply streams down into empty
    /// space instead of the view chasing every token.
    @State private var pinnedTurnID: UUID?
    @State private var viewportHeight: CGFloat = 0

    /// What the head is doing: a fresh reaction wins, then the turn's phase,
    /// then whether the user is typing.
    private var mood: AssistantMood {
        if let reaction = engine.reaction { return reaction }
        switch engine.phase {
        case .thinking: return .thinking
        case .working: return .searching
        case .reviewing: return .curious
        case .responding: return .responding
        case .idle: return focused ? .listening : .idle
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: AmgiSpacing.xl) {
                        if engine.turns.isEmpty {
                            welcome
                                .frame(maxWidth: .infinity, minHeight: max(0, viewportHeight - 40), alignment: .bottomLeading)
                        }
                        ForEach(engine.turns) { turn in
                            TurnView(
                                turn: turn,
                                isLatest: turn.id == engine.turns.last?.id,
                                phase: engine.phase,
                                mood: mood,
                                openSource: open,
                                onContinue: { engine.continueTurn() }
                            )
                            .id(turn.id)
                            .frame(minHeight: turn.id == pinnedTurnID ? pinnedHeight : nil, alignment: .top)
                        }
                        if let error = engine.errorMessage {
                            Text(error).amgiFont(.caption).foregroundStyle(palette.warning)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, AmgiSpacing.cardInset)
                    .padding(.vertical, AmgiSpacing.lg)
                    .frame(maxWidth: 760, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                // A resumed chat opens at its end; after that the view only
                // moves when the user sends, never per streamed token.
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewportHeight = $0 }
                #if os(iOS)
                // Tapping the conversation puts the keyboard away, as in
                // Messages. Simultaneous, so links and sources still work.
                .simultaneousGesture(TapGesture().onEnded { focused = false })
                #endif
                .onChange(of: engine.turns.count) { old, new in
                    // Only a send: it appends while the turn is starting.
                    // Opening a saved chat replaces turns while idle.
                    guard new > old, engine.phase != .idle, let last = engine.turns.last else { return }
                    pinnedTurnID = last.id
                    withAnimation(.smooth(duration: 0.35)) { proxy.scrollTo(last.id, anchor: .top) }
                }
                .onChange(of: engine.activeSession?.id) {
                    guard engine.phase == .idle else { return }
                    pinnedTurnID = nil
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
            AssistantComposer(
                engine: engine, focused: $focused, send: send,
                showContextPicker: { focused = false; showContextPicker = true },
                showConnections: { focused = false; showConnections = true }
            )
        }
        .background(panelChrome.mode == .floating ? Color.clear : palette.surface)
        .animation(AmgiMotion.quick, value: engine.contexts)
        .animation(AmgiMotion.quick, value: engine.attachments)
        .sheet(isPresented: $showHistory) { AssistantHistory(engine: engine).amgiSheetSize(.form) }
        .sheet(isPresented: $showContextPicker) { AssistantContextPicker(engine: engine).amgiSheetSize(.compact) }
        .sheet(isPresented: $showConnections) { AssistantConnectionsSheet().amgiSheetSize(.form) }
        .modifier(ChatGPTPlanWelcome(store: engine.providers))
        .sheet(item: $previewSource) { AssistantSourcePreview(source: $0, profile: engine.profile).amgiSheetSize(.form) }
        .sheet(item: Binding(get: { engine.pendingDraft }, set: { if $0 == nil { engine.resolveReview(nil) } })) { draft in
            AssistantFlashcardReview(draft: draft) { engine.resolveReview($0) }
                .interactiveDismissDisabled()
                .amgiSheetSize(.form)
        }
        .sheet(item: Binding(get: { engine.pendingFix }, set: { if $0 == nil { engine.resolveFix(nil) } })) { draft in
            AssistantNoteFixReview(draft: draft) { engine.resolveFix($0) }
                .interactiveDismissDisabled()
                .amgiSheetSize(.form)
        }
        // A core proposal (a write or destructive tool's plan from the tool
        // core) waiting on review before its commit call.
        .sheet(item: Binding(get: { engine.pendingProposal }, set: { if $0 == nil { engine.resolveProposal(false) } })) { proposal in
            AssistantProposalReview(proposal: proposal) { engine.resolveProposal($0) }
                .interactiveDismissDisabled()
                .amgiSheetSize(.form)
        }
        // The cloud-AI consent step (5.1.2(i)): a cloud turn is held until
        // the user allows that provider, then sent.
        .sheet(item: Binding(get: { engine.pendingConsent }, set: { if $0 == nil { engine.declineCloudConsent() } })) { provider in
            AssistantCloudConsentSheet(provider: provider) { allowed in
                if allowed { engine.acceptCloudConsent() } else { engine.declineCloudConsent() }
            }
            .amgiSheetSize(.form)
        }
        .alert("Rename chat", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Title", text: $newTitle)
            Button("Save") {
                if let session = renaming { Task { await engine.rename(session, title: newTitle) } }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        #if os(macOS)
        .frame(minWidth: 360, idealWidth: 440, maxWidth: .infinity)
        #endif
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: AmgiSpacing.sm) {
            Menu { chatMenu } label: {
                Image(systemName: "line.3.horizontal")
                    .modifier(HeaderButton())
            }
            .menuIndicator(.hidden)
            #if os(macOS)
            .menuStyle(.button)
            #endif
            .buttonStyle(.plain)
            .accessibilityLabel("Chats")

            Spacer(minLength: 0)

            // Craft-style floating title capsule; doubles as drag handle in floating mode.
            Text(engine.title)
                .amgiFont(.captionBold)
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)
                .contentTransition(.opacity)
                .padding(.horizontal, AmgiSpacing.md)
                .frame(height: headerControlSize)
                .background(palette.surfaceElevated, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(palette.separator.opacity(0.65), lineWidth: 0.6)
                }
                .shadow(color: .black.opacity(0.05), radius: 6, x: 0, y: 2)

            Spacer(minLength: 0)

            if !engine.turns.isEmpty {
                Button { engine.newChat() } label: {
                    Image(systemName: "square.and.pencil").modifier(HeaderButton())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("New chat")
            }

            if let minimize = panelChrome.minimize {
                Button(action: minimize) {
                    Image(systemName: "chevron.down").modifier(HeaderButton())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Minimize to prompt box")
            }

            Button(action: close) {
                Image(systemName: "xmark").modifier(HeaderButton())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .accessibilityIdentifier("assistant.close")
        }
        .padding(.horizontal, AmgiSpacing.md)
        .padding(.top, AmgiSpacing.md)
        .padding(.bottom, AmgiSpacing.xs)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 3)
                .onChanged { value in panelChrome.onHeaderDragChanged?(value.translation) }
                .onEnded { _ in panelChrome.onHeaderDragEnded?() },
            including: panelChrome.onHeaderDragChanged != nil ? .all : .subviews
        )
    }

    private var headerControlSize: CGFloat {
        #if os(macOS)
        34
        #else
        38
        #endif
    }

    @ViewBuilder private var chatMenu: some View {
        Section("Recent chats") {
            ForEach(engine.history.displayedSessions.prefix(5)) { session in
                Button { Task { await engine.select(session) } } label: {
                    if session.id == engine.activeSession?.id {
                        Label(session.title, systemImage: "checkmark")
                    } else {
                        Text(session.title)
                    }
                }
            }
            Button("All chats…", systemImage: "clock.arrow.circlepath") { focused = false; showHistory = true }
        }
        if let session = engine.activeSession {
            Section("This chat") {
                Button("Rename…", systemImage: "pencil") { newTitle = session.title; renaming = session }
                Button("Copy conversation", systemImage: "doc.on.doc") { copy(engine.transcript) }
                Button("Delete", systemImage: "trash", role: .destructive) { Task { await engine.delete(session) } }
            }
        }
        Button("New chat", systemImage: "square.and.pencil") { engine.newChat() }
        Section("Model: \(engine.model.name)") {
            Button("AI Connections…", systemImage: "link") { focused = false; showConnections = true }
        }
        if let togglePin = panelChrome.togglePin {
            Section {
                Button(
                    panelChrome.mode == .pinned ? "Float Window" : "Pin to Side",
                    systemImage: panelChrome.mode == .pinned ? "pip.exit" : "sidebar.right"
                ) {
                    togglePin()
                }
                .disabled(panelChrome.mode != .pinned && !panelChrome.canPinToSide)
            }
        }
    }

    // MARK: Empty state

    private var welcome: some View {
        VStack(alignment: .leading, spacing: AmgiSpacing.md) {
            AssistantHead(mood, gaze: focused ? CGPoint(x: 0.15, y: 0.75) : nil)
                .frame(width: 68, height: 68)
                .padding(.top, AmgiSpacing.xs)
            Text(greeting)
                .amgiFont(.sectionHeading)
                .foregroundStyle(palette.textPrimary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if engine.availability != .ready {
                Label(engine.availability.detail, systemImage: "lock.shield")
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
            } else if !engine.model.provider.isCloud {
                Label("Private, on this device", systemImage: "lock.shield")
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textTertiary)
            }
            VStack(alignment: .leading, spacing: AmgiSpacing.xxs) {
                Text("Suggestions")
                    .amgiFont(.captionBold)
                    .foregroundStyle(palette.textSecondary)
                    .padding(.bottom, AmgiSpacing.xxs)
                ForEach(ChatSuggestion.for(engine.contexts.first)) { suggestion in
                    SuggestionButton(suggestion: suggestion) { use(suggestion) }
                        .disabled(engine.isBusy)
                }
            }
        }
    }

    /// Tall enough that the pinned turn can sit at the very top.
    private var pinnedHeight: CGFloat {
        max(0, viewportHeight - AmgiSpacing.lg - AmgiSpacing.xl - 8)
    }

    private var greeting: String {
        guard let first = engine.contexts.first else { return L10n.text("What are we learning today?") }
        return switch first.type {
        case .deck: L10n.text("What shall we do with \(first.title)?")
        case .book, .chapter: L10n.text("Reading \(first.title)?")
        case .page: L10n.text("What's on \(first.title.lowercased())?")
        case .passage: L10n.text("Let's look at this passage.")
        case .note, .review: L10n.text("Let's dig into this card.")
        case .collection: L10n.text("What are we learning today?")
        case .library: L10n.text("Where shall we start?")
        case .today: L10n.text("Ready for today?")
        case .stats: L10n.text("Let's read your numbers.")
        case .search: L10n.text("Let's look at what you found.")
        case .shelf: L10n.text("What are you reading?")
        }
    }

    private func use(_ suggestion: ChatSuggestion) {
        if suggestion.sends {
            focused = false
            engine.send(suggestion.prompt)
        } else {
            engine.draft = suggestion.prompt
            focused = true
        }
    }

    private var canSend: Bool {
        !engine.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        guard canSend else { return }
        engine.send()
    }

    private func open(_ source: AssistantSource) {
        if let id = source.noteID {
            openNote(AssistantCitation(id: id, title: source.title, profile: engine.profile))
        } else {
            previewSource = source
        }
    }
}

private func copy(_ text: String) {
    #if os(macOS)
    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
    #else
    UIPasteboard.general.string = text
    #endif
}

private struct HeaderButton: ViewModifier {
    @Environment(\.palette) private var palette

    private var size: CGFloat {
        #if os(macOS)
        34
        #else
        38
        #endif
    }

    func body(content: Content) -> some View {
        content
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(palette.textPrimary)
            .frame(width: size, height: size)
            .background(palette.surfaceElevated, in: Circle())
            .overlay {
                Circle().strokeBorder(palette.separator.opacity(0.65), lineWidth: 0.6)
            }
            .shadow(color: .black.opacity(0.05), radius: 6, x: 0, y: 2)
            .contentShape(Circle())
    }
}

// MARK: - Turns

private struct TurnView: View {
    let turn: AssistantEngine.Turn
    let isLatest: Bool
    let phase: AssistantEngine.Phase
    let mood: AssistantMood
    let openSource: (AssistantSource) -> Void
    let onContinue: () -> Void
    @Environment(\.palette) private var palette

    private var isLive: Bool { isLatest && phase != .idle }

    var body: some View {
        VStack(alignment: .leading, spacing: AmgiSpacing.md) {
            if !turn.info.contexts.isEmpty || !turn.info.files.isEmpty {
                // What went with the message sits on top of it, as in Mail
                // or Messages — not left behind in the composer.
                ViewThatFits(in: .horizontal) {
                    sentChips
                    ScrollView(.horizontal, showsIndicators: false) { sentChips }
                        .scrollClipDisabled()
                        .defaultScrollAnchor(.trailing)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 48)
                .padding(.bottom, -AmgiSpacing.xs)
            }
            Text(turn.prompt)
                .amgiFont(.body)
                .foregroundStyle(palette.textPrimary)
                .textSelection(.enabled)
                .padding(.horizontal, AmgiSpacing.lg)
                .padding(.vertical, AmgiSpacing.md)
                .background(palette.background, in: RoundedRectangle(cornerRadius: AmgiRadius.card - 4, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 48)

            if isLatest {
                HStack(spacing: AmgiSpacing.sm) {
                    AssistantHead(mood, gaze: isLive ? headGaze : nil).frame(width: 28, height: 28)
                    if isLive, turn.reply.isEmpty {
                        Text(liveLabel)
                            .amgiFont(.caption)
                            .foregroundStyle(palette.textSecondary)
                            .contentTransition(.opacity)
                    }
                }
            }

            if !turn.steps.isEmpty {
                StepTrace(steps: turn.steps, isLive: isLive)
            }

            if !turn.reply.isEmpty {
                AssistantMarkdown(text: turn.reply)
            }

            if turn.usageLimited {
                ChatGPTUsageLimitCard()
            } else if let error = turn.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .amgiFont(.caption)
                    .foregroundStyle(palette.warning)
            } else if turn.stopped {
                Label("Stopped", systemImage: "stop.circle")
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textTertiary)
            }

            // The step budget ran out mid-turn: offer Continue, never stop
            // silently.
            if turn.continueOffered, isLatest {
                Button(action: onContinue) {
                    Label("Continue", systemImage: "arrowtriangle.forward")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, AmgiSpacing.md)
                        .padding(.vertical, AmgiSpacing.sm)
                        .background(palette.surfaceElevated, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if !turn.sources.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: AmgiSpacing.sm) {
                        ForEach(turn.sources) { source in
                            Button { openSource(source) } label: {
                                Label(source.title, systemImage: source.noteID != nil ? "note.text" : "doc.text")
                                    .amgiFont(.caption)
                                    .lineLimit(1)
                                    .foregroundStyle(palette.textPrimary)
                                    .padding(.horizontal, AmgiSpacing.md)
                                    .padding(.vertical, AmgiSpacing.sm)
                                    .background(palette.background, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if !turn.reply.isEmpty, !isLive {
                HStack(spacing: AmgiSpacing.lg) {
                    Button { copy(turn.reply) } label: { Image(systemName: "doc.on.doc") }
                        .accessibilityLabel("Copy")
                    ShareLink(item: turn.reply) { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel("Share")
                    if let model = turn.info.model {
                        Text(model)
                            .amgiFont(.micro)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(palette.textTertiary)
            }
        }
    }

    private var sentChips: some View {
        HStack(spacing: AmgiSpacing.sm) {
            ForEach(turn.info.contexts) { AssistantContextChip(context: $0) }
            ForEach(turn.info.files) { file in
                AssistantAttachmentChip(name: file.name, kind: file.kind, thumbnail: file.thumbnail)
            }
        }
    }

    /// While it works it looks down at the reply forming below and to its
    /// right; thinking looks away on its own; done, it looks back at you.
    private var headGaze: CGPoint? {
        switch phase {
        case .working, .responding: CGPoint(x: 0.5, y: 0.5)
        case .thinking, .reviewing, .idle: nil
        }
    }

    private var liveLabel: String {
        switch phase {
        case .thinking: L10n.text("Thinking…")
        case .working: L10n.text("Working on it…")
        case .reviewing: L10n.text("Waiting for your review")
        case .responding, .idle: ""
        }
    }

}

/// Tool activity and the model's between-tool narration, folded into one
/// line. While the turn runs, the line follows the latest step; once it
/// ends, it summarizes. The full trace opens only when asked.
private struct StepTrace: View {
    let steps: [AssistantStep]
    let isLive: Bool
    @State private var isExpanded = false
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
            Button {
                withAnimation(.snappy) { isExpanded.toggle() }
            } label: {
                HStack(spacing: AmgiSpacing.sm) {
                    summaryIcon.frame(width: 18)
                    Text(summary)
                        .lineLimit(1)
                        .foregroundStyle(palette.textSecondary)
                        .contentTransition(.opacity)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.textTertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .amgiFont(.caption)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(isExpanded ? Text("Hides the steps") : Text("Shows the steps"))

            if isExpanded {
                VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                    ForEach(steps) { step in StepRow(step: step) }
                }
                .padding(.leading, AmgiSpacing.md)
                .overlay(alignment: .leading) {
                    Rectangle().fill(palette.separator).frame(width: 1)
                }
                .transition(.opacity)
            }
        }
    }

    private var tools: [AssistantStep] { steps.filter { !$0.isNarration } }
    private var latest: AssistantStep? { tools.last ?? steps.last }
    private var failures: Int { tools.filter { $0.state == .failed }.count }

    private var summary: String {
        if isLive, let latest, !latest.isNarration { return latest.text }
        if isLive { return L10n.text("Thinking…") }
        let count = tools.count
        let base = count == 0
            ? L10n.text("Thought it through")
            : (count == 1 ? L10n.text("Used 1 tool") : L10n.text("Used \(count) tools"))
        guard failures > 0 else { return base }
        return base + " · " + (failures == 1 ? L10n.text("1 failed") : L10n.text("\(failures) failed"))
    }

    @ViewBuilder private var summaryIcon: some View {
        if isLive, latest?.state == .running {
            ProgressView().controlSize(.mini)
        } else if failures > 0 {
            Image(systemName: "exclamationmark.circle").foregroundStyle(palette.warning)
        } else {
            Image(systemName: "checklist").foregroundStyle(palette.textTertiary)
        }
    }
}

private struct StepRow: View {
    let step: AssistantStep
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: AmgiSpacing.sm) {
            Group {
                switch step.state {
                case .running: ProgressView().controlSize(.mini)
                case .done: Image(systemName: step.icon).foregroundStyle(step.isNarration ? palette.textTertiary : palette.positive)
                case .declined: Image(systemName: "hand.raised").foregroundStyle(palette.textTertiary)
                case .failed: Image(systemName: "exclamationmark.circle").foregroundStyle(palette.warning)
                }
            }
            .frame(width: 18)
            Text(step.text)
                .foregroundStyle(step.state == .failed ? palette.warning : palette.textSecondary)
                .italic(step.isNarration)
                .textSelection(.enabled)
        }
        .amgiFont(.caption)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - History

private struct AssistantHistory: View {
    let engine: AssistantEngine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    var body: some View {
        NavigationStack {
            List {
                ForEach(engine.history.displayedSessions) { session in
                    Button {
                        Task { await engine.select(session); dismiss() }
                    } label: {
                        VStack(alignment: .leading, spacing: AmgiSpacing.xxs) {
                            Text(session.title).amgiFont(.body).foregroundStyle(palette.textPrimary).lineLimit(1)
                            Text(session.updatedAt, style: .relative).amgiFont(.micro).foregroundStyle(palette.textTertiary)
                        }
                    }
                    .swipeActions {
                        Button("Delete", systemImage: "trash", role: .destructive) { Task { await engine.delete(session) } }
                    }
                }
            }
            .overlay {
                if engine.history.displayedSessions.isEmpty {
                    ContentUnavailableView("No chats yet", systemImage: "bubble.left.and.bubble.right")
                }
            }
            .navigationTitle("Chats")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Suggestions

/// Lightweight Craft-style suggestion row: borderless icon + label with a subtle
/// hover/press highlight so suggestions stay scannable and never crowd the composer.
private struct SuggestionButton: View {
    let suggestion: ChatSuggestion
    let action: () -> Void
    @Environment(\.palette) private var palette
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: AmgiSpacing.sm) {
                Image(systemName: suggestion.icon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: 18)
                Text(suggestion.title)
                    .amgiFont(.body)
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                    .multilineTextAlignment(.leading)
                if !suggestion.sends {
                    Image(systemName: "text.cursor")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.textTertiary)
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, AmgiSpacing.sm)
            .padding(.vertical, 7)
            .background(
                isHovered ? palette.textPrimary.opacity(0.05) : Color.clear,
                in: RoundedRectangle(cornerRadius: AmgiRadius.small, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: AmgiRadius.small, style: .continuous))
        }
        .buttonStyle(SuggestionPressStyle())
        #if os(macOS)
        .onHover { isHovered = $0 }
        #endif
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityHint(suggestion.sends ? Text("Sends now") : Text("Fills the message box"))
    }
}

private struct SuggestionPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

struct ChatSuggestion: Identifiable {
    var id: String { title }
    let title: String
    let icon: String
    let prompt: String
    /// Sends at once; otherwise fills the composer for the user to finish.
    let sends: Bool

    static func `for`(_ scope: AssistantContext?) -> [ChatSuggestion] {
        guard let scope else { return general }
        return switch scope.type {
        case .deck:
            [
                .init(title: L10n.text("How much is due here?"), icon: "calendar", prompt: L10n.text("How much is due in \(scope.title) today?"), sends: true),
                .init(title: L10n.text("Add cards to this deck…"), icon: "rectangle.stack.badge.plus", prompt: L10n.text("Make flashcards for \(scope.title) about "), sends: false),
                .init(title: L10n.text("Quiz me on this deck"), icon: "questionmark.bubble", prompt: L10n.text("Ask me one question at a time about \(scope.title)."), sends: true),
                .init(title: L10n.text("Start reviewing"), icon: "play.rectangle", prompt: L10n.text("Start reviewing \(scope.title)."), sends: true),
            ]
        case .note, .review:
            [
                .init(title: L10n.text("Explain this card"), icon: "lightbulb", prompt: L10n.text("Explain this card simply."), sends: true),
                .init(title: L10n.text("Give me a memory trick"), icon: "sparkle.magnifyingglass", prompt: L10n.text("Give me a mnemonic for this card."), sends: true),
                .init(title: L10n.text("Make related cards"), icon: "rectangle.stack.badge.plus", prompt: L10n.text("Make two flashcards related to this card."), sends: true),
                .init(title: L10n.text("Fix a mistake in this card…"), icon: "pencil", prompt: L10n.text("Fix this card: "), sends: false),
            ]
        case .passage:
            [
                .init(title: L10n.text("Explain this passage"), icon: "lightbulb", prompt: L10n.text("Explain this passage in plain words."), sends: true),
                .init(title: L10n.text("Define the hard words"), icon: "character.book.closed", prompt: L10n.text("List and define the difficult words in this passage."), sends: true),
                .init(title: L10n.text("Make cards from it"), icon: "rectangle.stack.badge.plus", prompt: L10n.text("Make flashcards from this passage."), sends: true),
                .init(title: L10n.text("Translate it"), icon: "globe", prompt: L10n.text("Translate this passage into "), sends: false),
            ]
        case .chapter, .book:
            [
                .init(title: L10n.text("Summarize this chapter"), icon: "text.alignleft", prompt: L10n.text("Summarize this chapter in a few sentences."), sends: true),
                .init(title: L10n.text("Make cards from this chapter"), icon: "rectangle.stack.badge.plus", prompt: L10n.text("Make flashcards from the key ideas in this chapter."), sends: true),
                .init(title: L10n.text("Quiz me on it"), icon: "questionmark.bubble", prompt: L10n.text("Ask me one question at a time about this chapter."), sends: true),
                .init(title: L10n.text("Explain a passage…"), icon: "text.quote", prompt: L10n.text("Explain this passage: "), sends: false),
            ]
        case .page:
            [
                .init(title: L10n.text("Summarize this page"), icon: "text.alignleft", prompt: L10n.text("Summarize this page in a few sentences."), sends: true),
                .init(title: L10n.text("Make cards from this page"), icon: "rectangle.stack.badge.plus", prompt: L10n.text("Make flashcards from the key ideas on this page."), sends: true),
                .init(title: L10n.text("Explain a passage…"), icon: "text.quote", prompt: L10n.text("Explain this passage: "), sends: false),
            ]
        case .collection, .library:
            general
        case .today:
            [
                .init(title: L10n.text("Plan today's session"), icon: "list.bullet.clipboard", prompt: L10n.text("Plan today's study session from what's due."), sends: true),
                .init(title: L10n.text("Which deck first?"), icon: "arrow.up.right", prompt: L10n.text("Which deck should I start with today, and why?"), sends: true),
                .init(title: L10n.text("Start reviewing"), icon: "play.rectangle", prompt: L10n.text("Start reviewing."), sends: true),
                .init(title: L10n.text("Quiz me"), icon: "questionmark.bubble", prompt: L10n.text("Quiz me with one question from something due today."), sends: true),
            ]
        case .stats:
            [
                .init(title: L10n.text("How am I doing?"), icon: "chart.line.uptrend.xyaxis", prompt: L10n.text("Read these statistics and tell me how my studying is going."), sends: true),
                .init(title: L10n.text("Explain my retention"), icon: "brain.head.profile", prompt: L10n.text("What explains my retention in these statistics, and what should I change?"), sends: true),
                .init(title: L10n.text("Forecast my workload"), icon: "calendar.badge.clock", prompt: L10n.text("What does my workload look like over the coming week?"), sends: true),
                .init(title: L10n.text("Suggest a daily goal"), icon: "target", prompt: L10n.text("Suggest a realistic daily goal based on these statistics."), sends: true),
            ]
        case .search:
            [
                .init(title: L10n.text("Summarize these notes"), icon: "text.alignleft", prompt: L10n.text("Summarize what these search results cover."), sends: true),
                .init(title: L10n.text("Quiz me on them"), icon: "questionmark.bubble", prompt: L10n.text("Ask me one question at a time about these notes."), sends: true),
                .init(title: L10n.text("Spot duplicates"), icon: "square.on.square", prompt: L10n.text("Are any of these notes duplicates or near-duplicates?"), sends: true),
                .init(title: L10n.text("Fill the gaps…"), icon: "rectangle.stack.badge.plus", prompt: L10n.text("Make flashcards about what these notes are missing on "), sends: false),
            ]
        case .shelf:
            [
                .init(title: L10n.text("What should I read next?"), icon: "book", prompt: L10n.text("Which book on my shelf should I read next, and why?"), sends: true),
                .init(title: L10n.text("Find a passage about…"), icon: "text.magnifyingglass", prompt: L10n.text("Find a passage in my books about "), sends: false),
                .init(title: L10n.text("Quiz me on my reading"), icon: "questionmark.bubble", prompt: L10n.text("Quiz me with one question from a book I'm reading."), sends: true),
            ]
        }
    }

    static var general: [ChatSuggestion] {
        [
                .init(title: L10n.text("What should I study today?"), icon: "calendar", prompt: L10n.text("What should I study today?"), sends: true),
                .init(title: L10n.text("Make flashcards about…"), icon: "rectangle.stack.badge.plus", prompt: L10n.text("Make flashcards about "), sends: false),
                .init(title: L10n.text("Find notes about…"), icon: "magnifyingglass", prompt: L10n.text("Find my notes about "), sends: false),
                .init(title: L10n.text("Quiz me"), icon: "questionmark.bubble", prompt: L10n.text("Quiz me with one question about something in my collection."), sends: true),
            ]
    }
}
