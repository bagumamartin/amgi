import Foundation
import Testing
import AnkiKit
@testable import BrowseFeature

@Suite("Browse row title HTML→plain-text extraction")
struct BrowsePlainTextTitleTests {

    private func note(sfld: String, flds: String = "", tags: String = "") -> NoteRecord {
        NoteRecord(
            id: NoteID(1), guid: "g1", mid: NotetypeID(1), mod: 0,
            tags: tags, flds: flds, sfld: sfld, csum: 0
        )
    }

    @Test func blockBoundaryBecomesSeparator() {
        let record = note(sfld: "Lanatoside B<div>Class/group: Triterpene</div>")
        #expect(browsePlainTextTitle(for: record) == "Lanatoside B · Class/group: Triterpene")
    }

    @Test func lineBreakBecomesSeparator() {
        #expect(plainTextFromHTMLFragment("Line one<br>Line two") == "Line one · Line two")
        #expect(plainTextFromHTMLFragment("Line one<br/>Line two") == "Line one · Line two")
    }

    @Test func paragraphsAndListItemsSeparate() {
        #expect(plainTextFromHTMLFragment("<p>First</p><p>Second</p>") == "First · Second")
        #expect(plainTextFromHTMLFragment("<ul><li>one</li><li>two</li></ul>") == "one · two")
    }

    @Test func inlineTagsAreDroppedWithoutSeparator() {
        #expect(plainTextFromHTMLFragment("<b>Bold</b> and <i>italic</i>") == "Bold and italic")
    }

    @Test func whitespaceCollapsesToSingleSpaces() {
        #expect(plainTextFromHTMLFragment("  spaced   out\ttext  ") == "spaced out text")
        #expect(plainTextFromHTMLFragment("a\n\nb") == "a · b")
    }

    @Test func adjacentBlockTagsDoNotStackSeparators() {
        #expect(plainTextFromHTMLFragment("<div><p>Only</p></div>") == "Only")
        #expect(plainTextFromHTMLFragment("a</div><div>b") == "a · b")
    }

    @Test func sortFieldWinsOverOtherFields() {
        let record = note(sfld: "Front", flds: "Front\u{1f}<div>Back</div>")
        #expect(browsePlainTextTitle(for: record) == "Front")
    }

    @Test func fallsThroughEmptySortFieldToFirstNonEmptyField() {
        let record = note(sfld: "", flds: "\u{1f}<div>Back</div>")
        #expect(browsePlainTextTitle(for: record) == "Back")
    }

    @Test func fallbackWhenEveryFieldIsBlank() {
        let record = note(sfld: "", flds: "")
        #expect(browsePlainTextTitle(for: record, fallback: "Basic") == "Basic")
        #expect(browsePlainTextTitle(for: record) == "Untitled note")
    }

    @Test func decodesCommonEntities() {
        #expect(plainTextFromHTMLFragment("A&nbsp;&amp;&nbsp;B &lt;5&gt;") == "A & B <5>")
    }

    @Test func dropsSoundReferencesFromText() {
        #expect(plainTextFromHTMLFragment("Word [sound:word.mp3]") == "Word")
    }

    @Test func mediaHintsWhenAllTextBlank() {
        #expect(browsePlainTextTitle(for: note(sfld: "", flds: "<img src=\"a.jpg\">")) == "Image note")
        #expect(browsePlainTextTitle(for: note(sfld: "", flds: "[sound:x.mp3]")) == "Audio note")
    }
}
