public import SwiftUI

// MARK: - Sheet size classes

/// Size classes for modals presented with `.sheet` / `.fullScreenCover` (the
/// latter is shimmed to a sheet on macOS) on macOS. Every sheet opens at a
/// size appropriate to its content and stays resizable down to its minimum;
/// on iOS/iPadOS the modifier is a no-op so detents and current behaviour are
/// untouched.
public enum AmgiSheetSize: Sendable {
    /// Short forms and confirmations: ~440pt wide, height fitted to content.
    case compact
    /// Typical forms (login, rename, tag, settings rows): 560×620 ideal.
    case form
    /// Editors and workspaces (note editor, template editor, browse, stats):
    /// 820×700 ideal.
    case large
    /// Image-occlusion editor and other big previews: 1000×760 ideal.
    case document
}

extension AmgiSheetSize {
    var minWidth: CGFloat {
        switch self {
        case .compact: 360
        case .form: 480
        case .large: 640
        case .document: 760
        }
    }

    var idealWidth: CGFloat {
        switch self {
        case .compact: 440
        case .form: 560
        case .large: 820
        case .document: 1000
        }
    }

    var minHeight: CGFloat {
        switch self {
        case .compact: 240
        case .form: 420
        case .large: 520
        case .document: 560
        }
    }

    /// Nil for `.compact`, whose height is fitted to the content instead.
    var idealHeight: CGFloat? {
        switch self {
        case .compact: nil
        case .form: 620
        case .large: 700
        case .document: 760
        }
    }
}

#if os(macOS)
/// Proposes the sheet's opening size: the class's ideal dimensions, except
/// `.compact`, which fits its height at the ideal width (clamped to the min
/// bounds) so short sheets don't open with dead space.
private struct AmgiSheetPresentationSizing: PresentationSizing, Sendable {
    let size: AmgiSheetSize

    func proposedSize(
        for root: PresentationSizingRoot,
        context: PresentationSizingContext
    ) -> ProposedViewSize {
        switch size {
        case .compact:
            let fitted = root.sizeThatFits(ProposedViewSize(width: size.idealWidth, height: nil))
            return ProposedViewSize(
                width: max(size.minWidth, min(size.idealWidth, fitted.width)),
                height: max(size.minHeight, fitted.height)
            )
        case .form, .large, .document:
            return ProposedViewSize(width: size.idealWidth, height: size.idealHeight ?? size.minHeight)
        }
    }
}
#endif

public extension View {
    /// Sizes a sheet's content on macOS: the sheet opens at the class's ideal
    /// size (height fitted for `.compact`) and is resizable down to the class
    /// minimum via the content frame. No-op on iOS/iPadOS/watchOS, where sheet
    /// detents keep governing presentation.
    @ViewBuilder
    func amgiSheetSize(_ size: AmgiSheetSize) -> some View {
        #if os(macOS)
        self
            .presentationSizing(AmgiSheetPresentationSizing(size: size))
            .frame(
                minWidth: size.minWidth,
                idealWidth: size.idealWidth,
                maxWidth: .infinity,
                minHeight: size.minHeight,
                idealHeight: size.idealHeight ?? size.minHeight,
                maxHeight: .infinity
            )
        #else
        self
        #endif
    }

    /// On macOS, forms presented in a sheet use the grouped style so labels
    /// and values align in columns and section headers sit above their
    /// sections (the macOS default form style floats headers in the value
    /// column and truncates labels). No-op elsewhere. Apply to the sheet
    /// content; the style propagates to any `Form` inside through the
    /// environment.
    @ViewBuilder
    func amgiSheetFormStyle() -> some View {
        #if os(macOS)
        formStyle(.grouped)
        #else
        self
        #endif
    }
}
