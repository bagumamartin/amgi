public import SwiftUI
import AmgiTheme
import AmgiUI

/// How the assistant surface is currently hosted.
enum AssistantPanelMode: Equatable {
    /// Compact sheet (iPhone).
    case sheet
    /// Translucent floating card anchored bottom-right over the window.
    case floating
    /// Full-height docked right-hand peer pane alongside the window content.
    case pinned
}

struct AssistantPanelChrome {
    var mode: AssistantPanelMode = .sheet
    var canPinToSide: Bool = false
    var togglePin: (@MainActor () -> Void)? = nil
}

extension EnvironmentValues {
    @Entry var assistantPanelChrome = AssistantPanelChrome()
}

public extension View {
    /// Presents the Study Assistant using the unified non-modal spatial shell:
    /// - On macOS & regular-width iPad: a translucent floating card by default,
    ///   with a `Pin to Side` option in the chat menu to dock as a full-height
    ///   right-hand peer pane when the window has enough width.
    /// - On compact-width iOS: a large interactive sheet.
    func assistantPanel(
        isPresented: Binding<Bool>,
        initialPrompt: String? = nil,
        contexts: [AssistantContext],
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
    let onDismiss: (() -> Void)?
    let onRoute: (@MainActor (AssistantRoute) -> Void)?
    let onOpenNote: (@MainActor (AssistantCitation) -> Void)?
    let onNoteSaved: (@MainActor () -> Void)?

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.palette) private var palette
    @AppStorage("ijuka.assistant.pinned") private var isPinned = false

    @State private var containerWidth: CGFloat = 0
    @State private var panelSize = CGSize(width: 420, height: 620)
    @State private var pinnedWidth: CGFloat = 400
    @State private var resizeOrigin: CGSize?
    @State private var pinnedResizeOrigin: CGFloat?
    @State private var retainedEngine: AssistantEngine?

    /// Minimum window width required to dock the assistant as a side-by-side peer pane.
    private let minWindowWidthForPin: CGFloat = 820

    private var supportsPanel: Bool {
        #if os(macOS)
        true
        #else
        horizontalSizeClass != .compact
        #endif
    }

    private var canPinToSide: Bool {
        supportsPanel && containerWidth >= minWindowWidthForPin
    }

    private var effectivelyPinned: Bool {
        isPresented && canPinToSide && isPinned
    }

    private var effectivelyFloating: Bool {
        isPresented && supportsPanel && !effectivelyPinned
    }

    private func close() {
        isPresented = false
        if supportsPanel { onDismiss?() }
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

    @ViewBuilder
    private func surface(mode: AssistantPanelMode) -> some View {
        StudyAssistantView(
            initialPrompt: initialPrompt,
            contexts: contexts,
            onRoute: onRoute,
            onOpenNote: onOpenNote,
            onClose: close,
            onNoteSaved: onNoteSaved,
            externalEngine: $retainedEngine
        )
        .environment(
            \.assistantPanelChrome,
            AssistantPanelChrome(
                mode: mode,
                canPinToSide: canPinToSide,
                togglePin: supportsPanel ? togglePin : nil
            )
        )
    }

    func body(content: Content) -> some View {
        Group {
            if supportsPanel {
                desktopLayout(content)
            } else {
                content.sheet(isPresented: $isPresented, onDismiss: onDismiss) {
                    surface(mode: .sheet)
                        .presentationDetents([.large])
                        .presentationDragIndicator(.visible)
                        .presentationCornerRadius(32)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { containerWidth = $0 }
        .onChange(of: isPresented) { _, presented in
            if !presented {
                retainedEngine?.stop()
                retainedEngine = nil
            }
        }
        .onDisappear {
            retainedEngine?.stop()
            retainedEngine = nil
        }
    }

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
                    let width = min(panelSize.width, max(340, geometry.size.width - 32))
                    let height = min(panelSize.height, max(360, geometry.size.height - 32))
                    let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)

                    surface(mode: .floating)
                        .frame(width: width, height: height)
                        .amgiMaterial(.regular, in: shape)
                        .clipShape(shape)
                        .amgiMaterialElevation(shape, radius: 22, y: 10, opacity: 0.14)
                        #if os(macOS)
                        .overlay(alignment: .topLeading) {
                            floatingResizeHandle
                        }
                        #endif
                        .padding(16)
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
                            DragGesture(minimumDistance: 2)
                                .onChanged { value in
                                    if pinnedResizeOrigin == nil { pinnedResizeOrigin = pinnedWidth }
                                    guard let origin = pinnedResizeOrigin else { return }
                                    let maxAllowed = max(360, containerWidth * 0.48)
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
                .frame(width: min(pinnedWidth, max(340, containerWidth * 0.48)))
                .frame(maxHeight: .infinity)
                .background(palette.surface)
        }
    }

    #if os(macOS)
    /// Placed at top-left so it never collides with the composer card's bottom-left border.
    private var floatingResizeHandle: some View {
        Color.clear
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        if resizeOrigin == nil { resizeOrigin = panelSize }
                        guard let origin = resizeOrigin else { return }
                        panelSize = CGSize(
                            width: min(700, max(360, origin.width - value.translation.width)),
                            height: min(920, max(380, origin.height - value.translation.height))
                        )
                    }
                    .onEnded { _ in resizeOrigin = nil }
            )
            .accessibilityLabel("Resize assistant")
            .accessibilityAdjustableAction { direction in
                let delta: CGFloat = direction == .increment ? 40 : -40
                panelSize.width = min(700, max(360, panelSize.width + delta))
                panelSize.height = min(920, max(380, panelSize.height + delta))
            }
    }
    #endif
}
