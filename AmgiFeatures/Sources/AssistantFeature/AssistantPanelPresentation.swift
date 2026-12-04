public import SwiftUI
import AmgiAppCore
import AmgiTheme
import AmgiUI

/// How the assistant surface is currently hosted.
enum AssistantPanelMode: Equatable {
    /// Expanded full sheet (compact iOS).
    case sheet
    /// Translucent floating card over the window (macOS & regular iPad).
    case floating
    /// Full-height docked right-hand peer pane alongside the window content.
    case pinned
}

struct AssistantPanelChrome {
    var mode: AssistantPanelMode = .sheet
    var canPinToSide: Bool = false
    var togglePin: (@MainActor () -> Void)? = nil
    /// On compact iOS sheets, collapses back to the minimal floating prompt box.
    var minimize: (@MainActor () -> Void)? = nil
    /// On macOS/iPad floating cards, dragging the header repositions the widget.
    var onHeaderDragChanged: (@MainActor (CGSize) -> Void)? = nil
    var onHeaderDragEnded: (@MainActor () -> Void)? = nil
}

extension EnvironmentValues {
    @Entry var assistantPanelChrome = AssistantPanelChrome()
}

public extension View {
    /// Presents the Study Assistant using the unified non-modal spatial shell:
    /// - On macOS & regular-width iPad: a translucent, draggable floating card
    ///   positioned above lower controls (`floatingBottomClearance`), with a
    ///   `Pin to Side` option in the chat menu to dock as a full-height peer pane.
    /// - On compact-width iOS: opens as a minimal social-chat style prompt box
    ///   at the bottom (leaving the card/deck visible) with the mascot orb in
    ///   its top-right corner; expands to a full sheet on send or tap, and can
    ///   be minimized back to the prompt box at any time.
    func assistantPanel(
        isPresented: Binding<Bool>,
        initialPrompt: String? = nil,
        contexts: [AssistantContext],
        floatingBottomClearance: CGFloat = 84,
        onDismiss: (() -> Void)? = nil,
        onRoute: (@MainActor (AssistantRoute) -> Void)? = nil,
        onOpenNote: (@MainActor (AssistantCitation) -> Void)? = nil,
        onNoteSaved: (@MainActor () -> Void)? = nil
    ) -> some View {
        modifier(
            AssistantPanelPresentation(
                isPresented: isPresented,
                initialPrompt: initialPrompt,
                contexts: contexts,
                floatingBottomClearance: floatingBottomClearance,
                onDismiss: onDismiss,
                onRoute: onRoute,
                onOpenNote: onOpenNote,
                onNoteSaved: onNoteSaved
            )
        )
    }
}

private struct AssistantPanelPresentation: ViewModifier {
    @Binding var isPresented: Bool
    let initialPrompt: String?
    let contexts: [AssistantContext]
    let floatingBottomClearance: CGFloat
    let onDismiss: (() -> Void)?
    let onRoute: (@MainActor (AssistantRoute) -> Void)?
    let onOpenNote: (@MainActor (AssistantCitation) -> Void)?
    let onNoteSaved: (@MainActor () -> Void)?

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.palette) private var palette
    @AppStorage("ijuka.assistant.pinned") private var isPinned = false

    @State private var containerSize: CGSize = .zero
    @State private var panelSize = CGSize(width: 416, height: 590)
    @State private var pinnedWidth: CGFloat = 400
    @State private var resizeOrigin: CGSize?
    @State private var pinnedResizeOrigin: CGFloat?

    /// User-dragged offset from the default bottom-right anchor (above `floatingBottomClearance`).
    @State private var floatingOffset: CGSize = .zero
    @State private var dragOrigin: CGSize?

    /// Compact iOS: starts minimized as a bottom prompt box; expands on send or expand tap.
    @State private var isExpandedOnCompact = false

    @State private var retainedEngine: AssistantEngine?

    /// Minimum window width required to dock the assistant as a side-by-side peer pane.
    private let minWindowWidthForPin: CGFloat = 820
    private let edgeInset: CGFloat = 16

    private var supportsPanel: Bool {
        #if os(macOS)
        true
        #else
        horizontalSizeClass != .compact
        #endif
    }

    private var canPinToSide: Bool {
        supportsPanel && containerSize.width >= minWindowWidthForPin
    }

    private var effectivelyPinned: Bool {
        isPresented && canPinToSide && isPinned
    }

    private var effectivelyFloating: Bool {
        isPresented && supportsPanel && !effectivelyPinned
    }

    private func close() {
        isExpandedOnCompact = false
        isPresented = false
        onDismiss?()
    }

    private func togglePin() {
        guard canPinToSide else { return }
        if reduceMotion {
            isPinned.toggle()
        } else {
            withAnimation(.smooth(duration: 0.24)) {
                isPinned.toggle()
            }
        }
    }

    private func clampedFloatingOffset(_ proposed: CGSize, in bounds: CGSize, cardSize: CGSize) -> CGSize {
        let minOffsetX = -(max(0, bounds.width - cardSize.width - edgeInset * 2))
        let maxOffsetX: CGFloat = 0
        let minOffsetY = -(max(0, bounds.height - cardSize.height - floatingBottomClearance - edgeInset))
        let maxOffsetY: CGFloat = 0
        return CGSize(
            width: min(maxOffsetX, max(minOffsetX, proposed.width)),
            height: min(maxOffsetY, max(minOffsetY, proposed.height))
        )
    }

    private func makeChrome(mode: AssistantPanelMode, cardSize: CGSize, bounds: CGSize) -> AssistantPanelChrome {
        var chrome = AssistantPanelChrome(mode: mode, canPinToSide: canPinToSide)
        if supportsPanel {
            chrome.togglePin = { @MainActor in togglePin() }
        }
        if !supportsPanel && mode == .sheet {
            chrome.minimize = { @MainActor in isExpandedOnCompact = false }
        }
        if mode == .floating {
            chrome.onHeaderDragChanged = { @MainActor translation in
                if dragOrigin == nil { dragOrigin = floatingOffset }
                guard let origin = dragOrigin else { return }
                let next = CGSize(width: origin.width + translation.width, height: origin.height + translation.height)
                floatingOffset = clampedFloatingOffset(next, in: bounds, cardSize: cardSize)
            }
            chrome.onHeaderDragEnded = { @MainActor in dragOrigin = nil }
        }
        return chrome
    }

    @ViewBuilder
    private func surface(mode: AssistantPanelMode, cardSize: CGSize = .zero, bounds: CGSize = .zero) -> some View {
        StudyAssistantView(
            initialPrompt: initialPrompt,
            contexts: contexts,
            onRoute: onRoute,
            onOpenNote: onOpenNote,
            onClose: close,
            onNoteSaved: onNoteSaved,
            externalEngine: $retainedEngine
        )
        .environment(\.assistantPanelChrome, makeChrome(mode: mode, cardSize: cardSize, bounds: bounds))
    }

    func body(content: Content) -> some View {
        Group {
            if supportsPanel {
                desktopLayout(content)
            } else {
                compactLayout(content)
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { containerSize = $0 }
        .onChange(of: isPresented) { _, presented in
            if !presented {
                isExpandedOnCompact = false
                retainedEngine?.stop()
                // Keep retainedEngine so reopening in a related context is instant;
                // AssistantScopeRetention also restores across new windows.
                retainedEngine = nil
            }
        }
        .onChange(of: AccountStore.shared.selectionID) {
            retainedEngine?.stop()
            retainedEngine = nil
            isExpandedOnCompact = false
        }
        .onDisappear {
            retainedEngine?.stop()
            retainedEngine = nil
        }
    }

    // MARK: - macOS / Regular iPad Layout

    private func desktopLayout(_ content: Content) -> some View {
        HStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if effectivelyPinned {
                pinnedPane
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if effectivelyFloating {
                GeometryReader { geometry in
                    let maxHeight = max(340, geometry.size.height - floatingBottomClearance - edgeInset)
                    let width = min(panelSize.width, max(340, geometry.size.width - edgeInset * 2))
                    let height = min(panelSize.height, maxHeight)
                    let cardSize = CGSize(width: width, height: height)
                    let offset = clampedFloatingOffset(floatingOffset, in: geometry.size, cardSize: cardSize)
                    let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)

                    surface(mode: .floating, cardSize: cardSize, bounds: geometry.size)
                        .frame(width: width, height: height)
                        .background(palette.surfaceElevated.opacity(0.84), in: shape)
                        .amgiMaterial(.regular, in: shape)
                        .clipShape(shape)
                        .overlay {
                            shape.strokeBorder(palette.separator.opacity(0.75), lineWidth: 0.75)
                        }
                        .amgiMaterialElevation(shape, radius: 24, y: 10, opacity: 0.12)
                        #if os(macOS)
                        .overlay(alignment: .topLeading) {
                            floatingResizeHandle(maxHeight: maxHeight)
                        }
                        #endif
                        .padding(.trailing, edgeInset)
                        .padding(.bottom, floatingBottomClearance)
                        .offset(offset)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }
                .transition(
                    reduceMotion
                        ? .opacity
                        : .scale(scale: 0.96, anchor: .bottomTrailing).combined(with: .opacity)
                )
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: isPresented)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: effectivelyPinned)
    }

    private var pinnedPane: some View {
        HStack(spacing: 0) {
            #if os(macOS)
            Rectangle()
                .fill(palette.separator)
                .frame(width: 1)
                .overlay {
                    Color.clear
                        .frame(width: 10)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                                .onChanged { value in
                                    if pinnedResizeOrigin == nil { pinnedResizeOrigin = pinnedWidth }
                                    guard let origin = pinnedResizeOrigin else { return }
                                    let maxAllowed = max(360, containerSize.width * 0.48)
                                    pinnedWidth = min(maxAllowed, max(340, origin - value.translation.width))
                                }
                                .onEnded { _ in pinnedResizeOrigin = nil }
                        )
                }
                .accessibilityLabel("Resize assistant sidebar")
            #else
            Rectangle()
                .fill(palette.separator)
                .frame(width: 1)
            #endif

            surface(mode: .pinned)
                .frame(width: min(pinnedWidth, max(340, containerSize.width * 0.48)))
                .frame(maxHeight: .infinity)
                .background(palette.surface)
        }
    }

    // MARK: - Compact iOS Layout (Social-Chat Prompt Bar + Expandable Sheet)

    private func compactLayout(_ content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if isPresented && !isExpandedOnCompact {
                    AssistantCompactPromptBar(
                        initialPrompt: initialPrompt,
                        contexts: contexts,
                        bottomClearance: floatingBottomClearance,
                        onRoute: onRoute,
                        onOpenNote: onOpenNote,
                        onNoteSaved: onNoteSaved,
                        engine: $retainedEngine,
                        onExpand: { isExpandedOnCompact = true },
                        onClose: close
                    )
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .move(edge: .bottom).combined(with: .opacity)
                    )
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: isPresented)
            .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: isExpandedOnCompact)
            .sheet(
                isPresented: Binding(
                    get: { isPresented && isExpandedOnCompact },
                    set: { expanded in
                        if !expanded {
                            // Swiping down the sheet minimizes back to the prompt bar
                            // rather than discarding the user's context; X closes fully.
                            isExpandedOnCompact = false
                        }
                    }
                )
            ) {
                surface(mode: .sheet)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
                    .presentationCornerRadius(32)
            }
    }

    #if os(macOS)
    /// Placed at top-left so it never collides with the composer card's bottom-left border.
    private func floatingResizeHandle(maxHeight: CGFloat) -> some View {
        Color.clear
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { value in
                        if resizeOrigin == nil { resizeOrigin = panelSize }
                        guard let origin = resizeOrigin else { return }
                        panelSize = CGSize(
                            width: min(700, max(360, origin.width - value.translation.width)),
                            height: min(maxHeight, max(360, origin.height - value.translation.height))
                        )
                    }
                    .onEnded { _ in resizeOrigin = nil }
            )
            .accessibilityLabel("Resize assistant")
            .accessibilityAdjustableAction { direction in
                let delta: CGFloat = direction == .increment ? 40 : -40
                panelSize.width = min(700, max(360, panelSize.width + delta))
                panelSize.height = min(maxHeight, max(360, panelSize.height + delta))
            }
    }
    #endif
}

// MARK: - Compact iOS Minimized Prompt Bar

/// Social-chat style minimized prompt box on compact iOS: leaves the card or
/// deck visible above while the user composes, with the mascot orb perched in
/// the top-right corner of the box. Sending automatically expands to the full sheet.
private struct AssistantCompactPromptBar: View {
    let initialPrompt: String?
    let contexts: [AssistantContext]
    let bottomClearance: CGFloat
    let onRoute: (@MainActor (AssistantRoute) -> Void)?
    let onOpenNote: (@MainActor (AssistantCitation) -> Void)?
    let onNoteSaved: (@MainActor () -> Void)?
    @Binding var engine: AssistantEngine?
    let onExpand: @MainActor () -> Void
    let onClose: @MainActor () -> Void

    @Environment(\.palette) private var palette
    @Environment(\.assistantSceneNavigation) private var sceneNavigation
    @FocusState private var focused: Bool
    @State private var showContextPicker = false
    @State private var showConnections = false

    private var mood: AssistantMood {
        guard let engine else { return .idle }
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
            if let engine {
                VStack(spacing: 6) {
                    // Compact floating control strip: Expand + Close, opaque-backed so content never bleeds through.
                    HStack(spacing: 6) {
                        Button(action: onExpand) {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.system(size: 11, weight: .semibold))
                                Text(engine.turns.isEmpty ? "Expand" : "Show chat (\(engine.turns.count))")
                                    .amgiFont(.micro)
                                    .fontWeight(.medium)
                            }
                            .foregroundStyle(palette.textSecondary)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(palette.surfaceElevated, in: Capsule())
                            .overlay { Capsule().strokeBorder(palette.separator.opacity(0.65), lineWidth: 0.6) }
                            .shadow(color: .black.opacity(0.06), radius: 6, x: 0, y: 2)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Expand assistant")

                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(palette.textSecondary)
                                .frame(width: 28, height: 28)
                                .background(palette.surfaceElevated, in: Circle())
                                .overlay { Circle().strokeBorder(palette.separator.opacity(0.65), lineWidth: 0.6) }
                                .shadow(color: .black.opacity(0.06), radius: 6, x: 0, y: 2)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Close assistant")

                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, AmgiSpacing.md)
                    .padding(.trailing, 54) // Clear the top-right mascot orb

                    AssistantComposer(
                        engine: engine,
                        focused: $focused,
                        send: {
                            let trimmed = engine.draft.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            focused = false
                            engine.send()
                            onExpand()
                        },
                        showContextPicker: { focused = false; showContextPicker = true },
                        showConnections: { focused = false; showConnections = true }
                    )
                }
                .overlay(alignment: .topTrailing) {
                    // Mascot orb perched cleanly on the top-right corner of the minimized prompt box.
                    Button(action: onExpand) {
                        AssistantHead(mood, gaze: focused ? CGPoint(x: -0.35, y: 0.55) : nil)
                            .frame(width: 34, height: 34)
                            .frame(width: 44, height: 44)
                            .background(palette.surfaceElevated, in: Circle())
                            .overlay { Circle().strokeBorder(palette.separator.opacity(0.65), lineWidth: 0.6) }
                            .shadow(color: .black.opacity(0.10), radius: 10, x: 0, y: 4)
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, AmgiSpacing.md)
                    .offset(y: 6)
                    .accessibilityLabel("Expand assistant")
                }
                .sheet(isPresented: $showContextPicker) { AssistantContextPicker(engine: engine).amgiSheetSize(.compact) }
                .sheet(isPresented: $showConnections) { AssistantConnectionsSheet().amgiSheetSize(.form) }
            }
        }
        // Clear the bottom tab bar / answer bar when the keyboard is dismissed;
        // when focused, SwiftUI lifts the overlay cleanly above the keyboard.
        .padding(.bottom, focused ? AmgiSpacing.xs : max(AmgiSpacing.sm, bottomClearance - 20))
        .animation(.smooth(duration: 0.2), value: focused)
        .task {
            if let existing = engine {
                await existing.updateLiveContext(contexts)
                focused = true
                return
            }
            do {
                let created = try AssistantEngine(contexts: contexts)
                let routeHandler = onRoute ?? sceneNavigation.route
                created.toolbox.open = { route in
                    onClose()
                    routeHandler(route)
                }
                if let onNoteSaved { created.toolbox.noteSaved = onNoteSaved }
                engine = created
                // Focus immediately once the composer mounts so the keyboard opens automatically.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(60))
                    focused = true
                }
                await created.prepare()
                if let initialPrompt, !initialPrompt.isEmpty { created.draft = initialPrompt }
            } catch {
                onExpand()
            }
        }
        .onChange(of: contexts) { _, newContexts in
            guard let engine else { return }
            Task { await engine.updateLiveContext(newContexts) }
        }
    }
}
