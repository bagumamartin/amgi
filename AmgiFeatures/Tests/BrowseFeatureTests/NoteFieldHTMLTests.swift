import Foundation
import Testing
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
@testable import BrowseFeature

@Suite("Note field HTML codec")
struct NoteFieldHTMLTests {
    @Test func emptyStaysEmpty() {
        #expect(NoteFieldHTML.roundTrip("") == "")
        #expect(NoteFieldHTML.attributedString(from: "").string == "")
    }

    @Test func plainTextRoundTrips() {
        #expect(NoteFieldHTML.roundTrip("hello") == "hello")
    }

    @Test func newlinesBecomeBrAndBack() {
        let html = "line one<br>line two"
        let attributed = NoteFieldHTML.attributedString(from: html)
        #expect(attributed.string == "line one\nline two")
        #expect(NoteFieldHTML.encode(attributed) == html)
    }

    @Test func brVariantsBecomeNewlines() {
        #expect(NoteFieldHTML.attributedString(from: "a<br/>b").string == "a\nb")
        #expect(NoteFieldHTML.attributedString(from: "a<br />b").string == "a\nb")
        #expect(NoteFieldHTML.attributedString(from: "a<BR>b").string == "a\nb")
    }

    @Test func divAndParagraphClosesBecomeNewlines() {
        let html = "<div>first</div><div>second</div>"
        #expect(NoteFieldHTML.attributedString(from: html).string == "first\nsecond")
        #expect(NoteFieldHTML.roundTrip(html) == "first<br>second")
        #expect(NoteFieldHTML.attributedString(from: "<p>a</p><p>b</p>").string == "a\nb")
    }

    @Test func internalBlankLineSurvives() {
        let attributed = NoteFieldHTML.attributedString(from: "a<br><br>b")
        #expect(attributed.string == "a\n\nb")
        #expect(NoteFieldHTML.encode(attributed) == "a<br><br>b")
    }

    @Test func boldItalicUnderlineStrikeRoundTrip() {
        let html = "<b>bold</b> <i>italic</i> <u>under</u> <s>strike</s>"
        let attributed = NoteFieldHTML.attributedString(from: html)
        #expect(attributed.string == "bold italic under strike")

        let full = NSRange(location: 0, length: attributed.length)
        var sawBold = false
        var sawItalic = false
        var sawUnderline = false
        var sawStrike = false
        attributed.enumerateAttributes(in: full, options: []) { attributes, _, _ in
            let style = NoteFieldHTML.style(from: attributes)
            if style.bold { sawBold = true }
            if style.italic { sawItalic = true }
            if style.underline { sawUnderline = true }
            if style.strike { sawStrike = true }
        }
        #expect(sawBold)
        #expect(sawItalic)
        #expect(sawUnderline)
        #expect(sawStrike)
        #expect(NoteFieldHTML.encode(attributed) == html)
    }

    @Test func stackedInlineTagsRoundTripAsStyledRuns() {
        let html = "<b><i>both</i></b>"
        let attributed = NoteFieldHTML.attributedString(from: html)
        #expect(attributed.string == "both")
        let style = NoteFieldHTML.style(from: attributed.attributes(at: 0, effectiveRange: nil))
        #expect(style.bold)
        #expect(style.italic)
        let encoded = NoteFieldHTML.encode(attributed)
        let again = NoteFieldHTML.attributedString(from: encoded)
        let againStyle = NoteFieldHTML.style(from: again.attributes(at: 0, effectiveRange: nil))
        #expect(againStyle.bold)
        #expect(againStyle.italic)
        #expect(again.string == "both")
    }

    @Test func strongAndEmMapToBoldItalic() {
        let attributed = NoteFieldHTML.attributedString(from: "<strong>a</strong><em>b</em>")
        #expect(attributed.string == "ab")
        #expect(NoteFieldHTML.style(from: attributed.attributes(at: 0, effectiveRange: nil)).bold)
        #expect(NoteFieldHTML.style(from: attributed.attributes(at: 1, effectiveRange: nil)).italic)
    }

    @Test func unknownTagsKeepInnerTextAndBlockBreaks() {
        let html = #"<span class="foo">keep</span><div>next</div>"#
        #expect(NoteFieldHTML.attributedString(from: html).string == "keep\nnext")
    }

    @Test func entitiesDecodeOnLoadAndEscapeOnSave() {
        let attributed = NoteFieldHTML.attributedString(from: "A &amp; B &lt;C&gt;")
        #expect(attributed.string == "A & B <C>")
        #expect(NoteFieldHTML.encode(attributed) == "A &amp; B &lt;C&gt;")
    }

    @Test func mathjaxNormalizesToDelimitedTex() {
        let inline = #"<anki-mathjax>x^2</anki-mathjax>"#
        #expect(NoteFieldHTML.normalizeMathJax(inline) == #"\(x^2\)"#)
        let block = #"<anki-mathjax block="true">x^2</anki-mathjax>"#
        #expect(NoteFieldHTML.normalizeMathJax(block) == #"\[x^2\]"#)
        #expect(NoteFieldHTML.attributedString(from: inline).string == #"\(x^2\)"#)
    }

    @Test func typedNewlinesEncodeAsBr() {
        let attributed = NSAttributedString(
            string: "front\nback",
            attributes: NoteFieldHTML.attributes(for: .init(), font: NoteFieldHTML.defaultFont())
        )
        #expect(NoteFieldHTML.encode(attributed) == "front<br>back")
    }

    @Test func listsRoundTripAsUlLi() {
        let html = "<ul><li>alpha</li><li>beta</li></ul>"
        let attributed = NoteFieldHTML.attributedString(from: html)
        #expect(attributed.string == "alpha\nbeta")
        #expect(NoteFieldHTML.listKind(in: attributed, at: 0) == .bullet)
        let encoded = NoteFieldHTML.encode(attributed)
        #expect(encoded.contains("<ul"))
        #expect(encoded.contains("<li>alpha</li>"))
        #expect(encoded.contains("<li>beta</li>"))
    }

    @Test func clozeOrdinalPicksNextNumber() {
        #expect(NoteFieldHTML.nextClozeOrdinal(in: ["{{c1::one}} and {{c3::three}}"]) == 4)
        let wrapped = NoteFieldHTML.wrapCloze("hello world", selected: NSRange(location: 6, length: 5), ordinal: 2)
        #expect(wrapped.text == "hello {{c2::world}}")
    }

    @Test func emptyParagraphStartsAList() {
        let font = NoteFieldHTML.defaultFont()
        let attributed = NSMutableAttributedString()
        _ = NoteFieldHTML.toggleListKind(
            on: attributed,
            range: NSRange(location: 0, length: 0),
            kind: .bullet,
            font: font
        )
        #expect(NoteFieldHTML.listKind(in: attributed, at: 0) == .bullet)
        let encoded = NoteFieldHTML.encode(attributed)
        #expect(encoded.contains("<ul"))
        #expect(encoded.contains("list-style-type: disc"))
    }

    @Test func letterAndRomanListsRoundTrip() {
        let html = #"<ol style="list-style-type: lower-alpha; text-align: left"><li>alpha</li></ol>"#
        let attributed = NoteFieldHTML.attributedString(from: html)
        #expect(NoteFieldHTML.listKind(in: attributed, at: 0) == .lowerAlpha)
        #expect(NoteFieldHTML.encode(attributed).contains("lower-alpha"))
    }

    @Test func explicitAlignmentRoundTrips() {
        let html = #"<div style="text-align: left">hello</div>"#
        let attributed = NoteFieldHTML.attributedString(from: html)
        #expect(NoteFieldHTML.blockStyle(in: attributed, at: 0).alignment == .left)
        #expect(NoteFieldHTML.encode(attributed).contains("text-align: left"))
    }

    @Test func indentIsStoredOnParagraph() {
        let font = NoteFieldHTML.defaultFont()
        let attributed = NSMutableAttributedString(
            string: "hello",
            attributes: NoteFieldHTML.attributes(for: .init(), font: font)
        )
        NoteFieldHTML.changeIndent(on: attributed, range: NSRange(location: 0, length: 0), delta: 1, font: font)
        #expect(NoteFieldHTML.blockStyle(in: attributed, at: 0).indent == 1)
        #expect(NoteFieldHTML.encode(attributed).contains("margin-left"))
    }

    @Test func imageTagRoundTrips() {
        let html = #"<img src="paste-cat.jpg">"#
        #expect(NoteFieldHTML.roundTrip(html) == html)
    }

    @Test func imageAttachmentEncodesFilenameWithoutCustomAttribute() {
        let font = NoteFieldHTML.defaultFont()
        let attributed = NoteFieldHTML.imagePlaceholder(filename: "paste-cat.jpg", font: font)
        let stripped = NSMutableAttributedString(attributedString: attributed)
        stripped.enumerateAttributes(in: NSRange(location: 0, length: stripped.length)) { attributes, range, _ in
            var next = attributes
            next.removeValue(forKey: NoteFieldHTML.imageFilenameKey)
            stripped.setAttributes(next, range: range)
        }
        #expect(NoteFieldHTML.encode(stripped) == #"<img src="paste-cat.jpg">"#)
    }
}

// MARK: - Sup/sub, inline-toggle, undo, and marker coverage (editor fixes)

/// Minimal NoteFieldTextSurface for driving the shared edit/undo engine
/// without a live text view.
@MainActor
private final class FakeFieldSurface: NoteFieldTextSurface {
    let storage = NSTextStorage()
    let undoManager = UndoManager()
    // In the app each toolbar tap is a separate run-loop event, which the
    // undo manager already treats as one group; disabling event coalescing
    // here makes the per-action groups deterministic under test.
    init() { undoManager.groupsByEvent = false }
    var selection = NSRange(location: 0, length: 0)
    var typing: [NSAttributedString.Key: Any] = [:]

    var nfStorage: NSTextStorage? { storage }
    var nfUndoManager: UndoManager? { undoManager }
    var nfSelection: NSRange { selection }
    func nfSetSelection(_ range: NSRange) { selection = range }
    var nfTypingAttributes: [NSAttributedString.Key: Any] { typing }
    func nfSetTypingAttributes(_ attributes: [NSAttributedString.Key: Any]) { typing = attributes }
}

@Suite("Note field sup/sub and inline toggles")
@MainActor
struct NoteFieldSupSubTests {
    @Test func superscriptAndSubscriptRoundTrip() {
        let html = "x<sup>2</sup> and H<sub>2</sub>O"
        let attributed = NoteFieldHTML.attributedString(from: html)
        #expect(attributed.string == "x2 and H2O")
        #expect(NoteFieldHTML.style(from: attributed.attributes(at: 1, effectiveRange: nil)).superscript)
        #expect(NoteFieldHTML.style(from: attributed.attributes(at: 8, effectiveRange: nil)).subscript)
        #expect(NoteFieldHTML.encode(attributed) == html)
    }

    /// Typing a formula the way people do: style on at the caret, type the
    /// digit, style off, keep typing.
    @Test func caretToggledScriptsWrapOnlyTheTypedDigit() {
        let font = NoteFieldHTML.defaultFont()
        let surface = FakeFieldSurface()
        surface.storage.setAttributedString(NoteFieldHTML.attributedString(from: "H"))
        surface.typing = surface.storage.attributes(at: 0, effectiveRange: nil)
        func type(_ text: String) {
            surface.storage.append(NSAttributedString(string: text, attributes: surface.typing))
            surface.selection = NSRange(location: surface.storage.length, length: 0)
        }
        surface.selection = NSRange(location: 1, length: 0)
        NoteFieldEdit.toggle(surface, target: surface, \.subscript, font: font, name: "Subscript")
        type("2")
        NoteFieldEdit.toggle(surface, target: surface, \.subscript, font: font, name: "Subscript")
        type("O and E=mc")
        NoteFieldEdit.toggle(surface, target: surface, \.superscript, font: font, name: "Superscript")
        type("2")
        NoteFieldEdit.toggle(surface, target: surface, \.superscript, font: font, name: "Superscript")
        type(" end")
        #expect(NoteFieldHTML.encode(surface.storage) == "H<sub>2</sub>O and E=mc<sup>2</sup> end")
    }

    /// Selecting one character and applying a script affects that character
    /// alone, and switching sup ↔ sub replaces rather than nests.
    @Test func selectedScriptsAreExclusiveAndScoped() {
        let font = NoteFieldHTML.defaultFont()
        let surface = FakeFieldSurface()
        surface.storage.setAttributedString(NoteFieldHTML.attributedString(from: "H2O"))
        surface.selection = NSRange(location: 1, length: 1)
        NoteFieldEdit.toggle(surface, target: surface, \.superscript, font: font, name: "Superscript")
        #expect(NoteFieldHTML.encode(surface.storage) == "H<sup>2</sup>O")
        NoteFieldEdit.toggle(surface, target: surface, \.subscript, font: font, name: "Subscript")
        #expect(NoteFieldHTML.encode(surface.storage) == "H<sub>2</sub>O")
        NoteFieldEdit.toggle(surface, target: surface, \.subscript, font: font, name: "Subscript")
        #expect(NoteFieldHTML.encode(surface.storage) == "H2O")
    }

    /// At the caret, switching to subscript drops a pending superscript.
    @Test func caretScriptSwitchDropsTheOther() {
        let font = NoteFieldHTML.defaultFont()
        let surface = FakeFieldSurface()
        surface.storage.setAttributedString(NoteFieldHTML.attributedString(from: "x"))
        surface.typing = surface.storage.attributes(at: 0, effectiveRange: nil)
        surface.selection = NSRange(location: 1, length: 0)
        NoteFieldEdit.toggle(surface, target: surface, \.superscript, font: font, name: "Superscript")
        NoteFieldEdit.toggle(surface, target: surface, \.subscript, font: font, name: "Subscript")
        let style = NoteFieldHTML.style(from: surface.typing)
        #expect(style.subscript)
        #expect(!style.superscript)
    }

    @Test func supNestedInBoldRoundTrips() {
        let html = "<b>a<sup>2</sup> and <sub>3</sub></b>"
        let attributed = NoteFieldHTML.attributedString(from: html)
        #expect(attributed.string == "a2 and 3")
        let supStyle = NoteFieldHTML.style(from: attributed.attributes(at: 1, effectiveRange: nil))
        #expect(supStyle.bold)
        #expect(supStyle.superscript)
        #expect(!supStyle.subscript)
        let subStyle = NoteFieldHTML.style(from: attributed.attributes(at: 7, effectiveRange: nil))
        #expect(subStyle.bold)
        #expect(subStyle.subscript)
        #expect(!subStyle.superscript)
        // Re-encode and re-parse: still bold + script after a full round trip.
        let encoded = NoteFieldHTML.encode(attributed)
        let again = NoteFieldHTML.attributedString(from: encoded)
        #expect(NoteFieldHTML.style(from: again.attributes(at: 1, effectiveRange: nil)).bold)
        #expect(NoteFieldHTML.style(from: again.attributes(at: 1, effectiveRange: nil)).superscript)
        #expect(NoteFieldHTML.style(from: again.attributes(at: 7, effectiveRange: nil)).subscript)
    }

    @Test func inlineToggleInsideListItemPreservesTheList() {
        let font = NoteFieldHTML.defaultFont()
        let surface = FakeFieldSurface()
        surface.storage.setAttributedString(
            NoteFieldHTML.attributedString(from: "<ul><li>alpha</li><li>beta</li></ul>")
        )
        surface.selection = NSRange(location: 0, length: 5) // "alpha"
        NoteFieldEdit.toggle(surface, target: surface, \.bold, font: font, name: "Bold")
        // The paragraph is still a bullet list after the inline toggle.
        #expect(NoteFieldHTML.listKind(in: surface.storage, at: 0) == .bullet)
        #expect(NoteFieldHTML.style(from: surface.storage.attributes(at: 0, effectiveRange: nil)).bold)
        let encoded = NoteFieldHTML.encode(surface.storage)
        #expect(encoded.contains("<ul"))
        #expect(encoded.contains("<li><b>alpha</b></li>"))
        // Undo removes the bold but keeps the list.
        surface.undoManager.undo()
        #expect(!NoteFieldHTML.style(from: surface.storage.attributes(at: 0, effectiveRange: nil)).bold)
        #expect(NoteFieldHTML.listKind(in: surface.storage, at: 0) == .bullet)
        #expect(NoteFieldHTML.encode(surface.storage).contains("<ul"))
    }

    @Test func inlineTogglePreservesAlignmentAndIndent() {
        let font = NoteFieldHTML.defaultFont()
        let attributed = NSMutableAttributedString(
            string: "hello",
            attributes: NoteFieldHTML.attributes(
                for: .init(), font: font,
                alignment: .center, indent: 2
            )
        )
        NoteFieldHTML.setInlineStyle(
            NoteFieldHTML.Style(bold: true), font: font, on: attributed,
            range: NSRange(location: 0, length: 5)
        )
        let block = NoteFieldHTML.blockStyle(in: attributed, at: 0)
        #expect(block.alignment == .center)
        #expect(block.indent == 2)
        #expect(NoteFieldHTML.style(from: attributed.attributes(at: 0, effectiveRange: nil)).bold)
    }

    @Test func togglingATraitOffRemovesTheAttribute() {
        let font = NoteFieldHTML.defaultFont()
        let attributed = NSMutableAttributedString(
            string: "hello",
            attributes: NoteFieldHTML.attributes(for: .init(underline: true, textColorHex: "#ff0000"), font: font)
        )
        NoteFieldHTML.setInlineStyle(.init(), font: font, on: attributed, range: NSRange(location: 0, length: 5))
        let attributes = attributed.attributes(at: 0, effectiveRange: nil)
        #expect(attributes[.underlineStyle] == nil || (attributes[.underlineStyle] as? NSNumber)?.intValue == 0)
        #expect(attributes[NoteFieldHTML.textColorHexKey] == nil)
        #expect(NoteFieldHTML.style(from: attributes).underline == false)
        #expect(NoteFieldHTML.style(from: attributes).textColorHex == nil)
    }

    @Test func selectionStyleRequiresUniformTraits() {
        let font = NoteFieldHTML.defaultFont()
        let html = "<b>ab</b>cd"
        let attributed = NoteFieldHTML.attributedString(from: html)
        let all = NoteFieldHTML.style(forSelectionIn: attributed, range: NSRange(location: 0, length: 4))
        #expect(!all.bold) // only "ab" is bold
        let boldPart = NoteFieldHTML.style(forSelectionIn: attributed, range: NSRange(location: 0, length: 2))
        #expect(boldPart.bold)
    }
}

@Suite("Note field undo engine")
@MainActor
struct NoteFieldUndoTests {
    private func makeSurface(_ html: String = "hello world") -> FakeFieldSurface {
        let surface = FakeFieldSurface()
        surface.storage.setAttributedString(
            NoteFieldHTML.attributedString(from: html, font: NoteFieldHTML.defaultFont())
        )
        surface.typing = NoteFieldHTML.attributes(for: .init(), font: NoteFieldHTML.defaultFont())
        return surface
    }

    @Test func boldIsOneUndoStepRestoringTextSelectionAndTyping() {
        let font = NoteFieldHTML.defaultFont()
        let surface = makeSurface()
        surface.selection = NSRange(location: 0, length: 5)
        NoteFieldEdit.toggle(surface, target: surface, \.bold, font: font, name: "Bold")
        #expect(NoteFieldHTML.style(from: surface.storage.attributes(at: 0, effectiveRange: nil)).bold)
        surface.undoManager.undo()
        #expect(surface.storage.string == "hello world")
        #expect(!NoteFieldHTML.style(from: surface.storage.attributes(at: 0, effectiveRange: nil)).bold)
        #expect(surface.selection == NSRange(location: 0, length: 5))
        surface.undoManager.redo()
        #expect(NoteFieldHTML.style(from: surface.storage.attributes(at: 0, effectiveRange: nil)).bold)
    }

    @Test func eachFormatActionIsItsOwnUndoStep() {
        let font = NoteFieldHTML.defaultFont()
        let surface = makeSurface()
        surface.selection = NSRange(location: 0, length: 5)
        NoteFieldEdit.toggle(surface, target: surface, \.bold, font: font, name: "Bold")
        NoteFieldEdit.toggle(surface, target: surface, \.italic, font: font, name: "Italic")
        surface.undoManager.undo() // undoes italic only
        let style = NoteFieldHTML.style(from: surface.storage.attributes(at: 0, effectiveRange: nil))
        #expect(style.bold)
        #expect(!style.italic)
        surface.undoManager.undo() // undoes bold
        let reverted = NoteFieldHTML.style(from: surface.storage.attributes(at: 0, effectiveRange: nil))
        #expect(!reverted.bold)
        #expect(!reverted.italic)
    }

    @Test func caretToggleAtEmptyFieldIsUndoableAndRestoresTypingAttributes() {
        let font = NoteFieldHTML.defaultFont()
        let surface = makeSurface("")
        surface.selection = NSRange(location: 0, length: 0)
        NoteFieldEdit.toggle(surface, target: surface, \.underline, font: font, name: "Underline")
        #expect(NoteFieldHTML.style(from: surface.typing).underline)
        surface.undoManager.undo()
        #expect(!NoteFieldHTML.style(from: surface.typing).underline)
    }

    @Test func colorActionUndoRestoresPreviousColor() {
        let font = NoteFieldHTML.defaultFont()
        let surface = makeSurface()
        surface.storage.setAttributedString(NSAttributedString(
            string: "red",
            attributes: NoteFieldHTML.attributes(for: .init(textColorHex: "#ff0000"), font: font)
        ))
        surface.selection = NSRange(location: 0, length: 3)
        NoteFieldEdit.applyTextColor(surface, target: surface, "#0000ff", font: font)
        #expect(NoteFieldHTML.style(from: surface.storage.attributes(at: 0, effectiveRange: nil)).textColorHex == "#0000ff")
        surface.undoManager.undo()
        #expect(NoteFieldHTML.style(from: surface.storage.attributes(at: 0, effectiveRange: nil)).textColorHex == "#ff0000")
        surface.undoManager.redo()
        #expect(NoteFieldHTML.style(from: surface.storage.attributes(at: 0, effectiveRange: nil)).textColorHex == "#0000ff")
    }

    @Test func clearFormattingKeepsTheList() {
        let font = NoteFieldHTML.defaultFont()
        let surface = FakeFieldSurface()
        surface.storage.setAttributedString(
            NoteFieldHTML.attributedString(from: "<ul><li><b>alpha</b></li></ul>")
        )
        surface.selection = NSRange(location: 0, length: 5)
        NoteFieldEdit.clearFormatting(surface, target: surface, font: font)
        #expect(!NoteFieldHTML.style(from: surface.storage.attributes(at: 0, effectiveRange: nil)).bold)
        #expect(NoteFieldHTML.listKind(in: surface.storage, at: 0) == .bullet)
        #expect(NoteFieldHTML.encode(surface.storage).contains("<ul"))
    }

    @Test func imageSizeUndoRestoresStoredWidth() {
        let font = NoteFieldHTML.defaultFont()
        let surface = FakeFieldSurface()
        let placeholder = NoteFieldHTML.imagePlaceholder(filename: "paste-cat.jpg", font: font)
        surface.storage.setAttributedString(placeholder)
        surface.selection = NSRange(location: 0, length: 1)
        NoteFieldEdit.applyImageSize(surface, target: surface, "320", at: 0)
        #expect(NoteFieldHTML.imageInfo(in: surface.storage, at: 0)?.width == "320")
        #expect(NoteFieldHTML.encode(surface.storage).contains(#"width="320""#))
        surface.undoManager.undo()
        #expect(NoteFieldHTML.imageInfo(in: surface.storage, at: 0)?.width == nil)
        #expect(NoteFieldHTML.encode(surface.storage) == #"<img src="paste-cat.jpg">"#)
    }
}

@Suite("Note field list markers and dimensions")
@MainActor
struct NoteFieldMarkerTests {
    @Test func markerTextCoversAllKinds() {
        #expect(NoteFieldHTML.markerText(for: .bullet, ordinal: 1) == "•")
        #expect(NoteFieldHTML.markerText(for: .circle, ordinal: 2) == "◦")
        #expect(NoteFieldHTML.markerText(for: .square, ordinal: 3) == "▪")
        #expect(NoteFieldHTML.markerText(for: .numbered, ordinal: 4) == "4.")
        #expect(NoteFieldHTML.markerText(for: .lowerAlpha, ordinal: 1) == "a.")
        #expect(NoteFieldHTML.markerText(for: .upperAlpha, ordinal: 27) == "AA.")
        #expect(NoteFieldHTML.markerText(for: .lowerRoman, ordinal: 4) == "iv.")
        #expect(NoteFieldHTML.markerText(for: .upperRoman, ordinal: 9) == "IX.")
    }

    @Test func listMarkersCountConsecutiveItems() {
        let html = "<ol><li>one</li><li>two</li></ol>plain<ul><li>x</li></ul>"
        let attributed = NoteFieldHTML.attributedString(from: html)
        let markers = NoteFieldHTML.listMarkers(in: attributed)
        #expect(markers[0] == "1.")
        #expect(markers[4] == "2.")
        #expect(markers[14] == "•")
    }

    @Test func parseDimensionAcceptsPxAndPlainNumbers() {
        #expect(NoteFieldHTML.parseDimension("320") == 320)
        #expect(NoteFieldHTML.parseDimension("320px") == 320)
        #expect(NoteFieldHTML.parseDimension("50%") == nil)
        #expect(NoteFieldHTML.parseDimension("auto") == nil)
    }
}
