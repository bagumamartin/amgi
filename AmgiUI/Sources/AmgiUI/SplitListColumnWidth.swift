public import SwiftUI
#if os(iOS)
import UIKit
#endif

/// The shared width of a split's middle ("list") column — Library and Browse
/// both use it, so the two screens match. macOS keeps a user-resizable range;
/// iPad takes a fixed width derived from the screen; iPhone takes the full
/// width (its split collapses to a stack anyway).
public enum SplitListColumnMetrics {
    /// macOS: the list column is at least an iPhone 15 Pro Max wide (430pt)
    /// and may be dragged wider. The floor is the point: NSSplitView
    /// restores a remembered width over `ideal`, which left Library ~387pt.
    public static let macMinWidth: CGFloat = 430
    public static let macIdealWidth: CGFloat = 430
    public static let macMaxWidth: CGFloat = 520

    /// iPad: the list equals an iPhone 15 Pro Max screen width (430pt) on
    /// every iPad whose screen short side reaches 820pt (iPad Air 11" and
    /// up); smaller iPads scale linearly (iPad mini, 744pt → ~390pt).
    static let fullShortSide: CGFloat = 820
    static let fullWidth: CGFloat = 430

    /// The width formula, pure so it stays testable without a window scene.
    public static func listWidth(forScreenShortSide shortSide: CGFloat) -> CGFloat {
        min(fullWidth, fullWidth * shortSide / fullShortSide)
    }

    #if os(iOS)
    /// The short side — the portrait width — of the screen hosting the app,
    /// so the column width is stable across rotation and Stage Manager
    /// resizing. Read from a window scene rather than `UIScreen.main`, which
    /// knows nothing about scenes; every scene on one display shares that
    /// display's screen, so any foreground scene resolves to the right one.
    @MainActor
    public static var screenShortSide: CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.keyWindow != nil && $0.activationState == .foregroundActive }
            ?? scenes.first { $0.activationState == .foregroundActive }
            ?? scenes.first
        guard let bounds = scene?.screen.bounds else { return fullShortSide }
        return min(bounds.width, bounds.height)
    }

    /// The list column width for the current screen. Nil on iPhone, where
    /// the list takes the full width; iPad callers fall back to their own
    /// legacy width when this is nil.
    @MainActor
    public static var currentListWidth: CGFloat? {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return nil }
        return listWidth(forScreenShortSide: screenShortSide)
    }
    #endif
}

public extension View {
    /// Sizes a `NavigationSplitView` middle column to the shared metric:
    /// 430–520 on macOS (floor = ideal), the screen-scaled fixed width
    /// on iPad, untouched on iPhone. Library's iPad pane arrangement is not a
    /// split view, so it sizes its list from `SplitListColumnMetrics` directly.
    @ViewBuilder
    func splitListColumnWidth() -> some View {
        #if os(macOS)
        navigationSplitViewColumnWidth(
            min: SplitListColumnMetrics.macMinWidth,
            ideal: SplitListColumnMetrics.macIdealWidth,
            max: SplitListColumnMetrics.macMaxWidth
        )
        #elseif os(iOS)
        if let width = SplitListColumnMetrics.currentListWidth {
            navigationSplitViewColumnWidth(width)
        } else {
            self
        }
        #else
        self
        #endif
    }
}
