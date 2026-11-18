public import Foundation

/// Custom `AttributedString` attributes the native card parser records as
/// *semantics* only. AmgiCardWeb is Foundation-only and cannot name
/// `NSUnderlineStyle`, `NSColor`, or `NSFont`, so the parser never stores
/// concrete presentation attributes; it stores plain values under these keys
/// and `NativeCardView` (SwiftUI scope) resolves them against the region's
/// base font size. This matters for sub/sup: a `.font` attribute on a run
/// overrides the view's `.font(...)`, so absolute glyph sizes must never be
/// baked in at parse time — only `NativeCardView` knows the region size.
public enum NativeCardAttribute {
    /// Signed script nesting depth: +1 per `<sup>` layer, -1 per `<sub>`.
    public enum ScriptLevel: CodableAttributedStringKey {
        public typealias Value = Int
        public static let name = "amgi.nativeCard.scriptLevel"
    }
    public enum Underline: CodableAttributedStringKey {
        public typealias Value = Bool
        public static let name = "amgi.nativeCard.underline"
    }
    public enum Strikethrough: CodableAttributedStringKey {
        public typealias Value = Bool
        public static let name = "amgi.nativeCard.strikethrough"
    }
    /// Normalized `#rrggbb` / `#rrggbbaa` colour string.
    public enum ForegroundColor: CodableAttributedStringKey {
        public typealias Value = String
        public static let name = "amgi.nativeCard.foregroundColor"
    }
    /// Normalized `#rrggbb` / `#rrggbbaa` colour string.
    public enum BackgroundColor: CodableAttributedStringKey {
        public typealias Value = String
        public static let name = "amgi.nativeCard.backgroundColor"
    }
}

/// Single source of truth for what the native card renderer can faithfully
/// render. `CardComplexity` gates cards with `unsupportedHTMLIssue(in:)` and
/// `NativeCardContent` parses with the same tokenizer and tables, so the two
/// can never disagree: every tag, attribute, and inline style property that
/// reaches the parser is one it renders, and anything else routes the card
/// to the WebView.
enum NativeCardSupport {
    // MARK: - Tags

    /// Inline formatting tags the parser turns into attributed runs.
    static let formattingTags: Set<String> = [
        "b", "strong", "i", "em", "u", "s", "strike", "del", "sub", "sup",
    ]
    /// Inline tags that may carry `style` (and `color`, for `font`).
    static let styleTags: Set<String> = ["font", "span"]
    /// Block containers; each opening tag starts a new text block.
    static let blockTags: Set<String> = ["div", "p", "center"]
    /// Pure separators.
    static let separatorTags: Set<String> = ["br", "hr"]
    /// Media.
    static let mediaTags: Set<String> = ["img"]

    /// Every tag the native renderer understands. Anything else fails the
    /// `CardComplexity` check.
    static let allowedTags: Set<String> = formattingTags
        .union(styleTags)
        .union(blockTags)
        .union(separatorTags)
        .union(mediaTags)

    /// Attributes the parser can render, per tag. `class`/`id` are accepted
    /// everywhere and ignored: appearance driven by card CSS is deliberately
    /// out of scope for the native renderer (it imposes uniform region
    /// typography), and the content-affecting subset of CSS is already caught
    /// by `CardComplexity`'s CSS markers. Any other attribute — `width` on an
    /// image, `size`/`face` on `font`, `dir` on a div — is lossy and routes
    /// the card to the WebView.
    private static let allowedAttributes: [String: Set<String>] = {
        var map: [String: Set<String>] = [
            "font": ["color", "style", "class", "id"],
            "span": ["style", "class", "id"],
            "div": ["style", "align", "class", "id"],
            "p": ["style", "align", "class", "id"],
            "center": ["style", "align", "class", "id"],
            "br": ["class", "id"],
            "hr": ["class", "id"],
            "img": ["src", "alt", "class", "id"],
        ]
        for tag in formattingTags { map[tag] = ["style", "class", "id"] }
        return map
    }()

    // MARK: - Inline styles

    /// Inline style properties the parser can render, on any text-bearing
    /// tag (formatting tags, `font`, `span`, and block containers, where they
    /// apply to the whole block). Any other property — `font-size`,
    /// `font-family`, `margin`, … — routes the card to the WebView, as does
    /// any unrecognized value of a supported property.
    static let supportedStyleProperties: Set<String> = [
        "color", "background-color", "font-weight", "font-style",
        "text-decoration", "text-align",
    ]

    enum StyleDeclaration {
        case property(name: String, value: String)
        case malformed(String)
    }

    /// Splits a `style` attribute into declarations. Property names are
    /// lowercased; a segment without `:` is malformed (and fails the gate).
    static func parseStyleDeclarations(_ style: String) -> [StyleDeclaration] {
        style.split(separator: ";").compactMap { raw in
            let segment = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !segment.isEmpty else { return nil }
            guard let colon = segment.firstIndex(of: ":") else {
                return .malformed(segment)
            }
            let name = segment[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = segment[segment.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            return .property(name: name, value: value)
        }
    }

    /// Whether a supported style property has a value the parser can render.
    static func isSupportedStyleValue(_ property: String, _ value: String) -> Bool {
        let v = value.lowercased()
        switch property {
        case "color", "background-color":
            return normalizeColor(v) != nil
        case "font-weight":
            return isFontWeightValue(v)
        case "font-style":
            return v == "normal" || v == "italic"
        case "text-decoration":
            let tokens = v.split(whereSeparator: \.isWhitespace).map(String.init)
            return !tokens.isEmpty
                && tokens.allSatisfy { ["none", "underline", "line-through"].contains($0) }
        case "text-align":
            return ["left", "center", "right"].contains(v)
        default:
            return false
        }
    }

    private static func isFontWeightValue(_ value: String) -> Bool {
        switch value {
        case "normal", "bold", "bolder", "lighter":
            return true
        default:
            guard let n = Int(value), n >= 100, n <= 900, n % 100 == 0 else { return false }
            return true
        }
    }

    /// Whether a `font-weight` value renders bold (`bold`/`bolder`/`700+`).
    static func isBoldWeight(_ value: String) -> Bool {
        switch value {
        case "bold", "bolder":
            return true
        case "normal", "lighter":
            return false
        default:
            guard let n = Int(value), n >= 700, n <= 900, n % 100 == 0 else { return false }
            return true
        }
    }

    // MARK: - Parsed inline style

    /// Style-derived values for one tag, ready to merge into a parser frame.
    struct ParsedInlineStyle {
        var weightOverride: Bool?
        var italicOverride: Bool?
        var underlineOverride: Bool?
        var strikeOverride: Bool?
        var foreground: String?
        var background: String?
        var alignment: NativeCardContent.NativeTextAlignment?
    }

    /// Parses a tag's `style` attribute (plus `font`'s `color` attribute, which
    /// an inline `color` declaration overrides, matching the CSS cascade).
    /// Unknown properties are ignored here — the gate has already routed
    /// them to the WebView; the parser stays defensive for direct callers.
    static func parseInlineStyle(_ style: String?, colorAttribute: String?) -> ParsedInlineStyle {
        var parsed = ParsedInlineStyle()
        parsed.foreground = colorAttribute.flatMap { normalizeColor($0) }
        guard let style else { return parsed }
        for declaration in parseStyleDeclarations(style) {
            guard case .property(let name, let value) = declaration else { continue }
            switch name {
            case "color":
                parsed.foreground = normalizeColor(value) ?? parsed.foreground
            case "background-color":
                parsed.background = normalizeColor(value)
            case "font-weight":
                parsed.weightOverride = isBoldWeight(value.lowercased())
            case "font-style":
                parsed.italicOverride = value.lowercased() == "italic"
            case "text-decoration":
                let tokens = value.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
                parsed.underlineOverride = tokens.contains("underline")
                parsed.strikeOverride = tokens.contains("line-through")
            case "text-align":
                parsed.alignment = alignment(from: value)
            default:
                break
            }
        }
        return parsed
    }

    static func alignment(from raw: String) -> NativeCardContent.NativeTextAlignment? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "left": return .left
        case "right": return .right
        case "center": return .center
        default: return nil
        }
    }

    // MARK: - Colours

    /// Normalizes a CSS colour to `#rrggbb` / `#rrggbbaa` (lowercase), or nil
    /// when the value is not understood — the gate routes those cards to the
    /// WebView rather than render a wrong colour.
    static func normalizeColor(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value == "transparent" { return "#00000000" }
        if let hex = namedColors[value] { return hex }
        if value.hasPrefix("#") {
            let digits = String(value.dropFirst())
            guard !digits.isEmpty, digits.allSatisfy(\.isHexDigit) else { return nil }
            switch digits.count {
            case 3, 4:
                // #rgb / #rgba short form: double each digit.
                return "#" + digits.map { "\($0)\($0)" }.joined()
            case 6, 8:
                return "#\(digits)"
            default:
                return nil
            }
        }
        for prefix in ["rgba(", "rgb("] where value.hasPrefix(prefix) && value.hasSuffix(")") {
            return normalizeRGB(String(value.dropFirst(prefix.count).dropLast()))
        }
        return nil
    }

    private static func normalizeRGB(_ inner: String) -> String? {
        let parts: [String]
        if inner.contains(",") {
            parts = inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        } else {
            // Modern space-separated syntax with an optional "/ alpha".
            parts = inner.replacingOccurrences(of: "/", with: " ")
                .split(whereSeparator: \.isWhitespace)
                .map(String.init)
        }
        guard parts.count == 3 || parts.count == 4 else { return nil }
        var channels: [Int] = []
        for part in parts[0..<3] {
            if part.hasSuffix("%") {
                guard let p = Double(part.dropLast()), let c = channel(p / 100 * 255) else { return nil }
                channels.append(c)
            } else {
                guard let d = Double(part), let c = channel(d) else { return nil }
                channels.append(c)
            }
        }
        let alpha: Int
        if parts.count == 4 {
            let a = parts[3]
            if a.hasSuffix("%") {
                guard let p = Double(a.dropLast()) else { return nil }
                alpha = Int(round(clamp(p / 100, 0, 1) * 255))
            } else {
                guard let d = Double(a) else { return nil }
                alpha = Int(round(clamp(d, 0, 1) * 255))
            }
        } else {
            alpha = 255
        }
        let hex = channels.map { String(format: "%02x", $0) }.joined()
        return alpha == 255 ? "#\(hex)" : "#\(hex)\(String(format: "%02x", alpha))"
    }

    private static func channel(_ value: Double) -> Int? {
        guard value.isFinite else { return nil }
        return Int(round(clamp(value, 0, 255)))
    }

    private static func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double {
        min(max(value, low), high)
    }

    /// Named CSS colours the parser recognizes (hex form). Cards using any
    /// other name are routed to the WebView by the gate, so the table does
    /// not have to be exhaustive to stay lossless.
    private static let namedColors: [String: String] = [
        "aliceblue": "#f0f8ff", "antiquewhite": "#faebd7", "aqua": "#00ffff",
        "aquamarine": "#7fffd4", "azure": "#f0ffff", "beige": "#f5f5dc",
        "bisque": "#ffe4c4", "black": "#000000", "blanchedalmond": "#ffebcd",
        "blue": "#0000ff", "blueviolet": "#8a2be2", "brown": "#a52a2a",
        "burlywood": "#deb887", "cadetblue": "#5f9ea0", "chartreuse": "#7fff00",
        "chocolate": "#d2691e", "coral": "#ff7f50", "cornflowerblue": "#6495ed",
        "cornsilk": "#fff8dc", "crimson": "#dc143c", "cyan": "#00ffff",
        "darkblue": "#00008b", "darkcyan": "#008b8b", "darkgoldenrod": "#b8860b",
        "darkgray": "#a9a9a9", "darkgreen": "#006400", "darkgrey": "#a9a9a9",
        "darkkhaki": "#bdb76b", "darkmagenta": "#8b008b", "darkolivegreen": "#556b2f",
        "darkorange": "#ff8c00", "darkorchid": "#9932cc", "darkred": "#8b0000",
        "darksalmon": "#e9967a", "darkseagreen": "#8fbc8f", "darkslateblue": "#483d8b",
        "darkslategray": "#2f4f4f", "darkslategrey": "#2f4f4f", "darkturquoise": "#00ced1",
        "darkviolet": "#9400d3", "deeppink": "#ff1493", "deepskyblue": "#00bfff",
        "dimgray": "#696969", "dimgrey": "#696969", "dodgerblue": "#1e90ff",
        "firebrick": "#b22222", "floralwhite": "#fffaf0", "forestgreen": "#228b22",
        "fuchsia": "#ff00ff", "gainsboro": "#dcdcdc", "ghostwhite": "#f8f8ff",
        "gold": "#ffd700", "goldenrod": "#daa520", "gray": "#808080",
        "green": "#008000", "greenyellow": "#adff2f", "grey": "#808080",
        "honeydew": "#f0fff0", "hotpink": "#ff69b4", "indianred": "#cd5c5c",
        "indigo": "#4b0082", "ivory": "#fffff0", "khaki": "#f0e68c",
        "lavender": "#e6e6fa", "lavenderblush": "#fff0f5", "lawngreen": "#7cfc00",
        "lemonchiffon": "#fffacd", "lightblue": "#add8e6", "lightcoral": "#f08080",
        "lightcyan": "#e0ffff", "lightgoldenrodyellow": "#fafad2", "lightgray": "#d3d3d3",
        "lightgreen": "#90ee90", "lightgrey": "#d3d3d3", "lightpink": "#ffb6c1",
        "lightsalmon": "#ffa07a", "lightseagreen": "#20b2aa", "lightskyblue": "#87cefa",
        "lightslategray": "#778899", "lightslategrey": "#778899", "lightsteelblue": "#b0c4de",
        "lightyellow": "#ffffe0", "lime": "#00ff00", "limegreen": "#32cd32",
        "linen": "#faf0e6", "magenta": "#ff00ff", "maroon": "#800000",
        "mediumaquamarine": "#66cdaa", "mediumblue": "#0000cd", "mediumorchid": "#ba55d3",
        "mediumpurple": "#9370db", "mediumseagreen": "#3cb371", "mediumslateblue": "#7b68ee",
        "mediumspringgreen": "#00fa9a", "mediumturquoise": "#48d1cc", "mediumvioletred": "#c71585",
        "midnightblue": "#191970", "mintcream": "#f5fffa", "mistyrose": "#ffe4e1",
        "moccasin": "#ffe4b5", "navajowhite": "#ffdead", "navy": "#000080",
        "oldlace": "#fdf5e6", "olive": "#808000", "olivedrab": "#6b8e23",
        "orange": "#ffa500", "orangered": "#ff4500", "orchid": "#da70d6",
        "palegoldenrod": "#eee8aa", "palegreen": "#98fb98", "paleturquoise": "#afeeee",
        "palevioletred": "#db7093", "papayawhip": "#ffefd5", "peachpuff": "#ffdab9",
        "peru": "#cd853f", "pink": "#ffc0cb", "plum": "#dda0dd",
        "powderblue": "#b0e0e6", "purple": "#800080", "rebeccapurple": "#663399",
        "red": "#ff0000", "rosybrown": "#bc8f8f", "royalblue": "#4169e1",
        "saddlebrown": "#8b4513", "salmon": "#fa8072", "sandybrown": "#f4a460",
        "seagreen": "#2e8b57", "seashell": "#fff5ee", "sienna": "#a0522d",
        "silver": "#c0c0c0", "skyblue": "#87ceeb", "slateblue": "#6a5acd",
        "slategray": "#708090", "slategrey": "#708090", "snow": "#fffafa",
        "springgreen": "#00ff7f", "steelblue": "#4682b4", "tan": "#d2b48c",
        "teal": "#008080", "thistle": "#d8bfd8", "tomato": "#ff6347",
        "turquoise": "#40e0d0", "violet": "#ee82ee", "wheat": "#f5deb3",
        "white": "#ffffff", "whitesmoke": "#f5f5f5", "yellow": "#ffff00",
        "yellowgreen": "#9acd32",
    ]

    // MARK: - Tokenizer

    struct HTMLTag {
        let name: String // lowercased
        let isClosing: Bool
        let isSelfClosing: Bool
        /// Attribute names lowercased, values verbatim.
        let attributes: [String: String]
    }

    enum HTMLToken {
        case text(String)
        case tag(HTMLTag)
    }

    /// Splits HTML into text and tag tokens. Comments and doctypes are
    /// skipped entirely — browsers ignore them too, so they are never a
    /// source of loss. A `<` that does not start a tag stays literal text,
    /// and quoted attribute values may contain `<`/`>` freely.
    static func tokenize(_ html: String) -> [HTMLToken] {
        var tokens: [HTMLToken] = []
        var index = html.startIndex
        var textStart = index

        func flushText(upTo end: String.Index) {
            if textStart < end {
                tokens.append(.text(String(html[textStart..<end])))
            }
        }

        while index < html.endIndex {
            guard html[index] == "<" else {
                index = html.index(after: index)
                continue
            }
            let rest = html[index...]
            if rest.hasPrefix("<!--") {
                flushText(upTo: index)
                index = rest.range(of: "-->")?.upperBound ?? html.endIndex
                textStart = index
                continue
            }
            if rest.hasPrefix("<!") {
                flushText(upTo: index)
                index = rest.range(of: ">")?.upperBound ?? html.endIndex
                textStart = index
                continue
            }
            var cursor = html.index(after: index)
            var isClosing = false
            if cursor < html.endIndex, html[cursor] == "/" {
                isClosing = true
                cursor = html.index(after: cursor)
            }
            guard cursor < html.endIndex, html[cursor].isLetter else {
                // Not a tag — keep the '<' as literal text.
                index = html.index(after: index)
                continue
            }
            flushText(upTo: index)

            var nameEnd = cursor
            while nameEnd < html.endIndex,
                  html[nameEnd].isLetter || html[nameEnd].isNumber || html[nameEnd] == "-" {
                nameEnd = html.index(after: nameEnd)
            }
            let name = String(html[cursor..<nameEnd]).lowercased()

            var attributes: [String: String] = [:]
            var isSelfClosing = false
            var scan = nameEnd
            while scan < html.endIndex {
                while scan < html.endIndex, html[scan].isWhitespace {
                    scan = html.index(after: scan)
                }
                if scan >= html.endIndex { break }
                if html[scan] == ">" {
                    scan = html.index(after: scan)
                    break
                }
                if html[scan] == "/" {
                    let next = html.index(after: scan)
                    if next < html.endIndex, html[next] == ">" {
                        isSelfClosing = true
                        scan = html.index(after: next)
                        break
                    }
                    scan = next
                    continue
                }
                let attrStart = scan
                while scan < html.endIndex,
                      html[scan].isLetter || html[scan].isNumber
                        || html[scan] == "-" || html[scan] == "_" || html[scan] == ":" {
                    scan = html.index(after: scan)
                }
                let attrName = String(html[attrStart..<scan]).lowercased()
                if attrName.isEmpty {
                    // Stray character inside the tag — skip it.
                    scan = html.index(after: scan)
                    continue
                }
                while scan < html.endIndex, html[scan].isWhitespace {
                    scan = html.index(after: scan)
                }
                if scan < html.endIndex, html[scan] == "=" {
                    scan = html.index(after: scan)
                    while scan < html.endIndex, html[scan].isWhitespace {
                        scan = html.index(after: scan)
                    }
                    if scan < html.endIndex, html[scan] == "\"" || html[scan] == "'" {
                        let quote = html[scan]
                        let valueStart = html.index(after: scan)
                        var valueEnd = valueStart
                        while valueEnd < html.endIndex, html[valueEnd] != quote {
                            valueEnd = html.index(after: valueEnd)
                        }
                        attributes[attrName] = String(html[valueStart..<valueEnd])
                        scan = valueEnd < html.endIndex ? html.index(after: valueEnd) : html.endIndex
                    } else {
                        let valueStart = scan
                        while scan < html.endIndex, !html[scan].isWhitespace, html[scan] != ">" {
                            scan = html.index(after: scan)
                        }
                        attributes[attrName] = String(html[valueStart..<scan])
                    }
                } else if !attrName.isEmpty {
                    attributes[attrName] = ""
                }
            }

            tokens.append(.tag(HTMLTag(
                name: name,
                isClosing: isClosing,
                isSelfClosing: isSelfClosing,
                attributes: attributes
            )))
            index = scan
            textStart = index
        }
        flushText(upTo: html.endIndex)
        return tokens
    }

    // MARK: - Gate

    /// Why the native renderer cannot faithfully render this HTML, or nil
    /// when it can. `CardComplexity` reports this string verbatim; the parser
    /// is guaranteed to only ever see HTML that passes.
    static func unsupportedHTMLIssue(in html: String) -> String? {
        for token in tokenize(html) {
            guard case .tag(let tag) = token else { continue }
            guard allowedTags.contains(tag.name) else {
                return "tag <\(tag.name)> in rendered HTML"
            }
            if let issue = attributeIssue(for: tag) { return issue }
            if let style = tag.attributes["style"] {
                // Separators and media render no text, so no style property on
                // them is renderable.
                if separatorTags.contains(tag.name) || mediaTags.contains(tag.name) {
                    return "style attribute on <\(tag.name)> in rendered HTML"
                }
                if let issue = styleIssue(in: style, on: tag.name) { return issue }
            }
        }
        return nil
    }

    private static func attributeIssue(for tag: HTMLTag) -> String? {
        let allowed = allowedAttributes[tag.name] ?? []
        if tag.name == "img",
           tag.attributes["src"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
            return "<img> without src in rendered HTML"
        }
        for name in tag.attributes.keys.sorted() {
            let value = tag.attributes[name] ?? ""
            guard allowed.contains(name) else {
                return "attribute '\(name)' on <\(tag.name)> in rendered HTML"
            }
            switch (tag.name, name) {
            case ("font", "color"):
                if normalizeColor(value) == nil {
                    return "color value '\(value)' on <font> in rendered HTML"
                }
            case ("div", "align"), ("p", "align"), ("center", "align"):
                if alignment(from: value) == nil {
                    return "align value '\(value)' on <\(tag.name)> in rendered HTML"
                }
            default:
                break
            }
        }
        return nil
    }

    private static func styleIssue(in style: String, on tag: String) -> String? {
        for declaration in parseStyleDeclarations(style) {
            switch declaration {
            case .malformed(let raw):
                return "malformed style declaration '\(raw)' on <\(tag)> in rendered HTML"
            case .property(let name, let value):
                guard supportedStyleProperties.contains(name) else {
                    return "style property '\(name)' on <\(tag)> in rendered HTML"
                }
                guard isSupportedStyleValue(name, value) else {
                    return "style value '\(value)' for '\(name)' on <\(tag)> in rendered HTML"
                }
            }
        }
        return nil
    }
}
