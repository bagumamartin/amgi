import Foundation

/// Decides whether a rendered card is simple enough for the native SwiftUI
/// renderer (R11). Deliberately conservative: anything off the allowlist —
/// unknown tags, unsupported attributes or inline style properties, cloze,
/// typed answer, MathJax, content-affecting CSS — routes the card to the
/// WebView so native rendering is never lossy. Tag, attribute, and style
/// rules come from `NativeCardSupport`, the same tables the parser uses, so
/// gate and parser cannot disagree.
public enum CardComplexity {
    /// Markers that require the WebView regardless of tags.
    private static let complexMarkers = [
        "[[type:",       // typed answer
        "class=\"cloze", // cloze deletion
        "class='cloze",
        #"\("#, #"\["#,  // MathJax delimiters
        "<anki-mathjax",
    ]

    /// CSS features that can change *content* (hide/show/inject/reposition),
    /// which the native renderer would silently ignore.
    private static let complexCSSMarkers = [
        "display", "visibility", "content:", "@media", "position",
    ]

    public static func isSimple(renderedFront: String, renderedBack: String, css: String) -> Bool {
        complexityIssue(renderedFront: renderedFront, renderedBack: renderedBack, css: css) == nil
    }

    /// Human-readable reason the card fails the simplicity check, or nil
    /// when it passes. Drives `isSimple` and the reviewer's diagnostics.
    public static func complexityIssue(renderedFront: String, renderedBack: String, css: String) -> String? {
        let html = (renderedFront + "\n" + renderedBack).lowercased()

        for marker in complexMarkers where html.contains(marker) {
            return "marker '\(marker)' in rendered HTML"
        }

        if let issue = NativeCardSupport.unsupportedHTMLIssue(in: html) {
            return issue
        }

        let lowerCSS = css.lowercased()
        for marker in complexCSSMarkers where lowerCSS.contains(marker) {
            return "CSS contains '\(marker)'"
        }

        return nil
    }
}
