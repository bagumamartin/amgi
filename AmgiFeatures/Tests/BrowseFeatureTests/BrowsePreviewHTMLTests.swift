import Foundation
import Testing
@testable import BrowseFeature

@Suite("Browse preview HTML")
struct BrowsePreviewHTMLTests {

    @Test func answerOnlyStripsQuestionBeforeAnswerRule() {
        let back = "Question text<hr id=answer>Classification and HPLC"
        #expect(BrowsePreviewHTML.answerHTML(from: back) == "Classification and HPLC")
    }

    @Test func answerOnlyAcceptsQuotedAnswerId() {
        let back = #"Front<hr id="answer">Back field"#
        #expect(BrowsePreviewHTML.answerHTML(from: back) == "Back field")
    }

    @Test func answerOnlyAcceptsSingleQuotedAnswerId() {
        let back = "Front<hr id='answer' />Back field"
        #expect(BrowsePreviewHTML.answerHTML(from: back) == "Back field")
    }

    @Test func answerOnlyKeepsBackWhenNoRule() {
        #expect(BrowsePreviewHTML.answerHTML(from: "just the back") == "just the back")
    }

    @Test func displayHTMLUsesFrontUntilAnswerIsShown() {
        #expect(
            BrowsePreviewHTML.displayHTML(
                front: "Q",
                back: "Q<hr id=answer>A",
                showAnswer: false,
                answerOnly: false
            ) == "Q"
        )
    }

    @Test func displayHTMLUsesFullBackWhenShowingAnswer() {
        #expect(
            BrowsePreviewHTML.displayHTML(
                front: "Q",
                back: "Q<hr id=answer>A",
                showAnswer: true,
                answerOnly: false
            ) == "Q<hr id=answer>A"
        )
    }

    @Test func displayHTMLAnswerOnlyIgnoresShowAnswerFlag() {
        #expect(
            BrowsePreviewHTML.displayHTML(
                front: "Q",
                back: "Q<hr id=answer>A",
                showAnswer: false,
                answerOnly: true
            ) == "A"
        )
    }

    @Test func wrappedDocumentUsesCardClassAndNotNightModeInLight() {
        let html = BrowsePreviewHTML.wrappedDocument(
            html: "Hello",
            css: ".card { color: black; }",
            isDarkMode: false,
            cardOrdinal: 0
        )
        #expect(html.contains("class=\"card card1\""))
        #expect(!html.contains("nightMode"))
        #expect(html.contains("Hello"))
    }

    @Test func wrappedDocumentAddsNightModeAndRewritesBlackInDark() {
        let html = BrowsePreviewHTML.wrappedDocument(
            html: "Hello",
            css: ".card { color: black; }",
            isDarkMode: true,
            cardOrdinal: 1
        )
        #expect(html.contains("card card2"))
        #expect(html.contains("nightMode"))
        #expect(html.contains("var(--amgi-card-fg)"))
        #expect(!html.contains("color: black"))
    }

    @Test func mediaFitRuleWinsOverCardTemplateCSS() {
        let fitRule = "img, video, svg { max-width: 100% !important; height: auto !important; }"
        let html = BrowsePreviewHTML.wrappedDocument(
            html: "<img src=\"wide.png\">",
            css: "img { width: 1200px; }",
            isDarkMode: false,
            cardOrdinal: 0
        )
        #expect(html.contains(fitRule))
        // The fit rule must land AFTER the injected card CSS, or the
        // template's own width wins and the image overflows the pane.
        let templateRange = html.range(of: "img { width: 1200px; }")
        let fitRange = html.range(of: fitRule)
        #expect(templateRange != nil && fitRange != nil)
        if let templateRange, let fitRange {
            #expect(templateRange.upperBound < fitRange.lowerBound)
        }
    }

    @Test func mathCardLoadsMathJax() {
        let doc = BrowsePreviewHTML.wrappedDocument(
            html: #"50 g/L \(\mathrm{NaNO}_{2}\)"#, css: "", isDarkMode: true, cardOrdinal: 0
        )
        #expect(doc.contains("mathjax/mathjax.js"))
        #expect(doc.contains("tex-chtml-full.js"))
        #expect(doc.contains("typesetPromise"))
    }

    @Test func plainCardSkipsMathJax() {
        let doc = BrowsePreviewHTML.wrappedDocument(html: "plain", css: "", isDarkMode: false, cardOrdinal: 0)
        #expect(!doc.contains("mathjax"))
    }

    @Test func ankiMathJaxElementsBecomeDelimiters() {
        #expect(BrowsePreviewHTML.normalizedMathJax("a<anki-mathjax>x^2</anki-mathjax>b") == #"a\(x^2\)b"#)
        #expect(BrowsePreviewHTML.normalizedMathJax(#"<anki-mathjax block="true">E=mc^2</anki-mathjax>"#) == #"\[E=mc^2\]"#)
    }
}
