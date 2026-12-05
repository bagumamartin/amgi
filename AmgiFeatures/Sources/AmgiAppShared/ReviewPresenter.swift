public import AnkiKit

/// Opens a review from the app root's own full-screen cover.
///
/// A cover attached inside an adaptive screen dies with that screen: on
/// iPad a window resize flips the deck screens between their pane and
/// stack layouts, which rebuilds them, dismissed the review and ended the
/// session. The root's cover sits above every such branch.
///
/// A stored host rather than an environment closure: SwiftUI can't compare
/// closures, so an environment value would invalidate every reader on each
/// root body evaluation (see `LookupPopupProviding`).
@MainActor
public final class ReviewPresenter {
    public static let shared = ReviewPresenter()
    private init() {}

    /// Set by the app root; nil where no root hosts reviews (previews,
    /// tests, macOS, which opens reviews in their own window).
    public var host: ((DeckID) -> Void)?

    /// Presents the review from the root. False when there is no host, so
    /// the caller presents it itself.
    @discardableResult
    public func present(_ deckID: DeckID) -> Bool {
        guard let host else { return false }
        host(deckID)
        return true
    }
}
