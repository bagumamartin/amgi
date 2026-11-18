public import Foundation

/// Structured content for the native card renderer (R11): the rendered HTML
/// of an allowlist-simple card reduced to display blocks plus extracted audio
/// file references. `CardComplexity` gates entry via `NativeCardSupport`, so
/// the parser only ever sees tags, attributes, and inline style properties it
/// can render; anything unrecognized is stripped.
///
/// Inline formatting is recorded as *semantics* on the runs —
/// `inlinePresentationIntent` for bold/italic and the custom
/// `NativeCardAttribute` keys for underline, strikethrough, sub/sup script
/// level, and colours (as normalized hex strings). Concrete fonts, baseline
/// offsets, and `Color` values are resolved later by `NativeCardView`, which
/// knows the region's base font size; a `.font` run attribute would override
/// the view's `.font(...)`, so the parser must never bake in absolute sizes.
public struct NativeCardContent: Sendable, Equatable {
    public enum NativeTextAlignment: Sendable, Equatable {
        case left
        case center
        case right
    }

    public enum Block: Sendable, Equatable {
        case text(AttributedString, alignment: NativeTextAlignment)
        case image(filename: String)
        case divider
    }

    public let blocks: [Block]
    public let audioFiles: [String]

    public init(blocks: [Block], audioFiles: [String]) {
        self.blocks = blocks
        self.audioFiles = audioFiles
    }

    // MARK: - Answer-side split

    public var hasDivider: Bool {
        blocks.contains { block in
            if case .divider = block { return true }
            return false
        }
    }

    /// Concatenated plain text of all text blocks (images/dividers skipped),
    /// whitespace-normalized.
    var normalizedPlainText: String {
        Self.normalize(blocks.compactMap { block in
            if case .text(let attributed, _) = block { return String(attributed.characters) }
            return nil
        }.joined(separator: " "))
    }

    /// Returns this side restructured so the `{{FrontSide}}` recap and the
    /// answer are separated by a real `.divider` block, plus the index of the
    /// first answer block.
    ///
    /// - A real `<hr>` in the template is authoritative.
    /// - Without one, the front side's normalized plain text is matched as a
    ///   prefix of this side's text — the `{{FrontSide}}` expansion IS the
    ///   front HTML — and the divider is synthesized at the exact character
    ///   where the front text ends. Templates that glue recap and answer into
    ///   one block (separated only by raw newlines, which are not block
    ///   boundaries) get their text block SPLIT mid-stream; otherwise the
    ///   whole side would inherit recap styling.
    /// - When no reliable split exists (front text empty, or the back
    ///   diverges from the front), returns self with a nil answer start: the
    ///   whole side renders as answer.
    public func resolvingBackAnswerSplit(front: NativeCardContent) -> (content: NativeCardContent, answerStart: Int?) {
        if let dividerIndex = blocks.firstIndex(where: { block in
            if case .divider = block { return true }
            return false
        }) {
            return (self, dividerIndex + 1)
        }

        let frontText = front.normalizedPlainText
        guard !frontText.isEmpty else { return (self, nil) }

        var remaining = Substring(frontText)

        for (index, block) in blocks.enumerated() {
            guard case .text(let attributed, _) = block else { continue }
            let normalized = Self.normalize(String(attributed.characters))
            if normalized.isEmpty { continue }

            // Front text already fully covered by earlier blocks: everything
            // from here on is answer.
            if remaining.isEmpty {
                return (insertingDivider(at: index), index + 1)
            }

            // The front text ends inside (or exactly at the end of) this
            // block: split it at the character boundary.
            if normalized.hasPrefix(remaining) {
                let offset = Self.offset(
                    afterConsuming: remaining.count,
                    in: String(attributed.characters)
                )
                return (splittingBlock(at: index, offset: offset), index + 2)
            }

            // The whole block is recap; keep consuming the front text.
            guard remaining.hasPrefix(normalized) else {
                // Back text diverges from the front — no reliable split.
                return (self, nil)
            }
            remaining = Substring(Self.normalize(String(remaining.dropFirst(normalized.count))))
        }

        // Front text never fully matched (back is recap-only or divergent).
        return (self, nil)
    }

    private func insertingDivider(at index: Int) -> NativeCardContent {
        var newBlocks = blocks
        newBlocks.insert(.divider, at: index)
        return NativeCardContent(blocks: newBlocks, audioFiles: audioFiles)
    }

    /// Splits the text block at `index` into `[recap, .divider, answer]` at
    /// the given character offset. Whitespace at the seam is discarded. When
    /// the answer side reduces to nothing (the front ends at the block's
    /// end), only a divider is appended after the block.
    private func splittingBlock(at index: Int, offset: Int) -> NativeCardContent {
        guard case .text(let attributed, let alignment) = blocks[index] else { return self }
        let characters = attributed.characters
        let splitIndex = characters.index(
            characters.startIndex,
            offsetBy: offset,
            limitedBy: characters.endIndex
        ) ?? characters.endIndex

        // Trim trailing whitespace off the recap slice.
        var recapEnd = splitIndex
        while recapEnd > characters.startIndex,
              characters[characters.index(before: recapEnd)].isWhitespace {
            recapEnd = characters.index(before: recapEnd)
        }
        // Skip leading whitespace off the answer slice.
        var answerStart = splitIndex
        while answerStart < characters.endIndex, characters[answerStart].isWhitespace {
            answerStart = characters.index(after: answerStart)
        }

        var newBlocks = blocks
        if answerStart >= characters.endIndex {
            newBlocks[index] = .text(AttributedString(attributed[characters.startIndex..<recapEnd]), alignment: alignment)
            newBlocks.insert(.divider, at: index + 1)
        } else {
            newBlocks.replaceSubrange(
                index...index,
                with: [
                    .text(AttributedString(attributed[characters.startIndex..<recapEnd]), alignment: alignment),
                    .divider,
                    .text(AttributedString(attributed[answerStart...]), alignment: alignment),
                ]
            )
        }
        return NativeCardContent(blocks: newBlocks, audioFiles: audioFiles)
    }

    /// Character offset in `original` right after its first `count`
    /// whitespace-collapsed characters — i.e. the recap/answer boundary
    /// within one block. Whitespace runs collapse to nothing here; the
    /// caller trims the seam.
    private static func offset(afterConsuming count: Int, in original: String) -> Int {
        var normalizedCount = 0
        var pendingSpace = false
        var offset = 0
        for character in original {
            if character.isWhitespace {
                if normalizedCount > 0 { pendingSpace = true }
            } else {
                if pendingSpace {
                    normalizedCount += 1
                    pendingSpace = false
                }
                normalizedCount += 1
                if normalizedCount >= count {
                    return offset + 1
                }
            }
            offset += 1
        }
        return offset
    }

    private static func normalize(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    public static func parse(html: String) -> NativeCardContent {
        var audioFiles: [String] = []
        let withoutSound = soundRegex.replacing(in: html) { match in
            audioFiles.append(match)
            return ""
        }

        var blocks: [Block] = []
        // Open tags accumulate on one shared stack across block boundaries,
        // so a style on an outer <div> keeps applying to nested blocks and an
        // unclosed <b> keeps its emphasis across a <br>, like in a browser.
        var stack: [StyleFrame] = []
        var current = AttributedString()

        func flush() {
            if let block = finishTextBlock(current, stack: stack) {
                blocks.append(block)
            }
            current = AttributedString()
        }

        for token in NativeCardSupport.tokenize(withoutSound) {
            switch token {
            case .text(let raw):
                appendRun(decodeEntities(raw), stack: stack, into: &current)
            case .tag(let tag):
                switch tag.name {
                case "hr":
                    flush()
                    blocks.append(.divider)
                case "img":
                    flush()
                    if let src = tag.attributes["src"], !src.isEmpty {
                        blocks.append(.image(filename: mediaFilename(from: src)))
                    }
                case "br":
                    flush()
                case let name where NativeCardSupport.blockTags.contains(name):
                    if tag.isClosing {
                        flush()
                        // Close the block and everything opened inside it.
                        if let index = stack.lastIndex(where: { $0.isBlock && $0.tagName == name }) {
                            stack.removeSubrange(index...)
                        }
                    } else if !tag.isSelfClosing {
                        flush()
                        stack.append(StyleFrame(blockTag: tag))
                    }
                default:
                    // Inline tags open/close frames on the shared stack.
                    if tag.isClosing {
                        if let index = stack.lastIndex(where: { !$0.isBlock && $0.tagName == tag.name }) {
                            stack.removeSubrange(index...)
                        }
                    } else if !tag.isSelfClosing {
                        stack.append(StyleFrame(inlineTag: tag))
                    }
                }
            }
        }
        flush()

        return NativeCardContent(blocks: blocks, audioFiles: audioFiles)
    }

    // MARK: - Regexes

    private static let soundRegex = try! NSRegularExpression(pattern: #"\[sound:([^\]]+)\]"#)

    /// Anki fields store a bare filename; WebView rewrite and some templates
    /// emit `amgi-asset://media/…` or a path. Native loading needs the last
    /// path component, percent-decoded.
    public static func mediaFilename(from src: String) -> String {
        var value = src.trimmingCharacters(in: .whitespacesAndNewlines)
        if let decoded = value.removingPercentEncoding, !decoded.isEmpty {
            value = decoded
        }
        if let schemeEnd = value.range(of: "://") {
            value = String(value[schemeEnd.upperBound...])
            if let slash = value.firstIndex(of: "/") {
                value = String(value[value.index(after: slash)...])
            }
        }
        if value.contains("/") {
            value = (value as NSString).lastPathComponent
        }
        return value
    }

    // MARK: - Inline text

    /// Finishes the text block accumulated so far: trims surrounding
    /// whitespace and picks the innermost block tag's alignment (blocks
    /// default to centered, matching Anki's default card CSS). Returns nil
    /// when the block reduces to whitespace.
    private static func finishTextBlock(_ attributed: AttributedString, stack: [StyleFrame]) -> Block? {
        let plain = String(attributed.characters)
        let trimmed = plain.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var result = attributed
        if let start = plain.range(of: trimmed) {
            let lower = result.index(result.startIndex, offsetByCharacters: plain.distance(from: plain.startIndex, to: start.lowerBound))
            let upper = result.index(lower, offsetByCharacters: trimmed.count)
            result = AttributedString(result[lower..<upper])
        }

        let alignment = stack.last(where: { $0.isBlock && $0.alignment != nil })?.alignment ?? .center
        return .text(result, alignment: alignment)
    }

    private static func appendRun(
        _ text: String,
        stack: [StyleFrame],
        into result: inout AttributedString
    ) {
        guard !text.isEmpty else { return }
        var run = AttributedString(text)

        var intent: InlinePresentationIntent = []
        if resolvedWeight(stack) { intent.insert(.stronglyEmphasized) }
        if resolvedItalic(stack) { intent.insert(.emphasized) }
        if !intent.isEmpty { run.inlinePresentationIntent = intent }

        let script = stack.reduce(0) { $0 + $1.scriptDelta }
        if script != 0 { run[NativeCardAttribute.ScriptLevel.self] = script }
        if resolvedUnderline(stack) { run[NativeCardAttribute.Underline.self] = true }
        if resolvedStrikethrough(stack) { run[NativeCardAttribute.Strikethrough.self] = true }
        if let foreground = stack.reversed().first(where: { $0.foreground != nil })?.foreground {
            run[NativeCardAttribute.ForegroundColor.self] = foreground
        }
        if let background = stack.reversed().first(where: { $0.background != nil })?.background {
            run[NativeCardAttribute.BackgroundColor.self] = background
        }

        result += run
    }

    /// The nearest frame that specifies weight wins: an author
    /// `font-weight` overrides an outer `<b>`, and `<b>`'s own UA weight in
    /// turn beats an inherited value — close enough to the CSS cascade for
    /// card markup.
    private static func resolvedWeight(_ stack: [StyleFrame]) -> Bool {
        for frame in stack.reversed() {
            if let override = frame.weightOverride { return override }
            if frame.elementBold { return true }
        }
        return false
    }

    private static func resolvedItalic(_ stack: [StyleFrame]) -> Bool {
        for frame in stack.reversed() {
            if let override = frame.italicOverride { return override }
            if frame.elementItalic { return true }
        }
        return false
    }

    private static func resolvedUnderline(_ stack: [StyleFrame]) -> Bool {
        for frame in stack.reversed() {
            if let override = frame.underlineOverride { return override }
            if frame.elementUnderline { return true }
        }
        return false
    }

    private static func resolvedStrikethrough(_ stack: [StyleFrame]) -> Bool {
        for frame in stack.reversed() {
            if let override = frame.strikeOverride { return override }
            if frame.elementStrike { return true }
        }
        return false
    }

    /// One open tag's contribution to the runs inside it.
    private struct StyleFrame {
        let tagName: String
        let isBlock: Bool

        // Element-implied semantics.
        var elementBold = false
        var elementItalic = false
        var elementUnderline = false
        var elementStrike = false
        var scriptDelta = 0

        // Author style overrides (nil = not specified).
        var weightOverride: Bool?
        var italicOverride: Bool?
        var underlineOverride: Bool?
        var strikeOverride: Bool?
        var foreground: String?
        var background: String?

        // Block-level only: text alignment.
        var alignment: NativeTextAlignment?

        init(inlineTag tag: NativeCardSupport.HTMLTag) {
            tagName = tag.name
            isBlock = false
            switch tag.name {
            case "b", "strong": elementBold = true
            case "i", "em": elementItalic = true
            case "u": elementUnderline = true
            case "s", "strike", "del": elementStrike = true
            case "sub": scriptDelta = -1
            case "sup": scriptDelta = 1
            default: break
            }
            let parsed = NativeCardSupport.parseInlineStyle(
                tag.attributes["style"],
                colorAttribute: tag.attributes["color"]
            )
            weightOverride = parsed.weightOverride
            italicOverride = parsed.italicOverride
            underlineOverride = parsed.underlineOverride
            strikeOverride = parsed.strikeOverride
            foreground = parsed.foreground
            background = parsed.background
        }

        init(blockTag tag: NativeCardSupport.HTMLTag) {
            tagName = tag.name
            isBlock = true
            let parsed = NativeCardSupport.parseInlineStyle(
                tag.attributes["style"],
                colorAttribute: nil
            )
            weightOverride = parsed.weightOverride
            italicOverride = parsed.italicOverride
            underlineOverride = parsed.underlineOverride
            strikeOverride = parsed.strikeOverride
            foreground = parsed.foreground
            background = parsed.background
            alignment = parsed.alignment ?? tag.attributes["align"].flatMap {
                NativeCardSupport.alignment(from: $0)
            }
        }
    }

    private static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = text
        let entities: [(String, String)] = [
            ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&"),
        ]
        for (entity, replacement) in entities {
            result = result.replacingOccurrences(of: entity, with: replacement)
        }
        return result
    }
}

private extension NSRegularExpression {
    /// Replaces every match with `transform(firstCaptureGroup)`.
    func replacing(in string: String, transform: (String) -> String) -> String {
        let ns = string as NSString
        var result = ""
        var cursor = 0
        for match in matches(in: string, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            result += transform(ns.substring(with: match.range(at: 1)))
            cursor = match.range.location + match.range.length
        }
        result += ns.substring(from: cursor)
        return result
    }
}
