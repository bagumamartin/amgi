import Foundation
import Testing
@testable import AmgiCardWeb

@Suite struct NativeCardContentTests {
    private func texts(_ content: NativeCardContent) -> [String] {
        content.blocks.compactMap {
            if case .text(let attributed, _) = $0 { return String(attributed.characters) }
            return nil
        }
    }

    @Test func plainTextIsOneBlock() {
        let content = NativeCardContent.parse(html: "猫")
        #expect(texts(content) == ["猫"])
        #expect(content.audioFiles.isEmpty)
    }

    @Test func brSplitsBlocks() {
        let content = NativeCardContent.parse(html: "cat<br>a small feline")
        #expect(texts(content) == ["cat", "a small feline"])
    }

    @Test func divsSplitBlocks() {
        let content = NativeCardContent.parse(html: "<div>front</div><div>back</div>")
        #expect(texts(content) == ["front", "back"])
    }

    @Test func hrBecomesDivider() {
        let content = NativeCardContent.parse(html: "a<hr>b")
        #expect(content.blocks.count == 3)
        #expect(content.blocks[1] == .divider)
    }

    @Test func imgBecomesImageBlock() {
        let content = NativeCardContent.parse(html: "<img src=\"cat.jpg\">")
        #expect(content.blocks == [.image(filename: "cat.jpg")])
    }

    @Test func imgSrcStripsAssetScheme() {
        let content = NativeCardContent.parse(html: "<img src=\"amgi-asset://media/paste-cat.jpg\">")
        #expect(content.blocks == [.image(filename: "paste-cat.jpg")])
    }

    @Test func soundMarkerExtractedNotRendered() {
        let content = NativeCardContent.parse(html: "hello [sound:hello.mp3]")
        #expect(content.audioFiles == ["hello.mp3"])
        #expect(texts(content) == ["hello"])
    }

    @Test func multipleSoundsKeepOrder() {
        let content = NativeCardContent.parse(html: "[sound:a.mp3][sound:b.mp3]")
        #expect(content.audioFiles == ["a.mp3", "b.mp3"])
        #expect(content.blocks.isEmpty)
    }

    @Test func boldSurvivesAsAttributedRun() {
        let content = NativeCardContent.parse(html: "a <b>bold</b> word")
        guard case .text(let attributed, _) = content.blocks.first else {
            Issue.record("expected text block")
            return
        }
        #expect(String(attributed.characters) == "a bold word")
        let hasBoldRun = attributed.runs.contains { run in
            run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
        }
        #expect(hasBoldRun)
    }

    @Test func italicSurvivesAsAttributedRun() {
        let content = NativeCardContent.parse(html: "an <i>example</i>")
        guard case .text(let attributed, _) = content.blocks.first else {
            Issue.record("expected text block")
            return
        }
        let hasItalicRun = attributed.runs.contains { run in
            run.inlinePresentationIntent?.contains(.emphasized) == true
        }
        #expect(hasItalicRun)
    }

    @Test func entitiesAreDecoded() {
        let content = NativeCardContent.parse(html: "a &amp; b&nbsp;&lt;c&gt;")
        #expect(texts(content) == ["a & b \u{003C}c\u{003E}"])
    }

    @Test func literalAsterisksAreNotMarkdown() {
        let content = NativeCardContent.parse(html: "2 * 3 * 4")
        #expect(texts(content) == ["2 * 3 * 4"])
    }

    @Test func emptyBlocksAreDropped() {
        let content = NativeCardContent.parse(html: "<div>a</div><div></div><br><div> </div>")
        #expect(texts(content) == ["a"])
    }

    @Test func unknownTagsAreStripped() {
        let content = NativeCardContent.parse(html: "<span style=\"x\">word</span>")
        #expect(texts(content) == ["word"])
    }

    @Test func textAlignLeftIsParsed() {
        let content = NativeCardContent.parse(html: #"<div style="text-align: left">hello</div>"#)
        guard case .text(_, let alignment) = content.blocks.first else {
            Issue.record("expected text block")
            return
        }
        #expect(alignment == .left)
        #expect(texts(content) == ["hello"])
    }

    // MARK: - Inline formatting semantics

    private func firstRuns(_ content: NativeCardContent) -> [AttributedString.Runs.Run] {
        guard case .text(let attributed, _) = content.blocks.first else { return [] }
        return Array(attributed.runs)
    }

    private func run(_ content: NativeCardContent, containing text: String) -> AttributedString.Runs.Run? {
        guard case .text(let attributed, _) = content.blocks.first else { return nil }
        return attributed.runs.first { String(attributed[$0.range].characters) == text }
    }

    @Test func underlineIsRecorded() {
        let content = NativeCardContent.parse(html: "a <u>under</u>")
        #expect(run(content, containing: "under")?[NativeCardAttribute.Underline.self] == true)
        #expect(run(content, containing: "a ")?[NativeCardAttribute.Underline.self] == nil)
    }

    @Test func strikethroughTagsAreRecorded() {
        for tag in ["s", "strike", "del"] {
            let content = NativeCardContent.parse(html: "<\(tag)>gone</\(tag)>")
            #expect(run(content, containing: "gone")?[NativeCardAttribute.Strikethrough.self] == true)
        }
    }

    @Test func subAndSupRecordScriptLevel() {
        let content = NativeCardContent.parse(html: "x<sub>2</sub> y<sup>3</sup>")
        #expect(run(content, containing: "2")?[NativeCardAttribute.ScriptLevel.self] == -1)
        #expect(run(content, containing: "3")?[NativeCardAttribute.ScriptLevel.self] == 1)
    }

    @Test func nestedScriptLevelsAccumulate() {
        let content = NativeCardContent.parse(html: "<sup>a<sub>b</sub></sup>")
        #expect(run(content, containing: "a")?[NativeCardAttribute.ScriptLevel.self] == 1)
        // sup (+1) and sub (-1) cancel out: no script attribute on the inner run.
        #expect(run(content, containing: "b")?[NativeCardAttribute.ScriptLevel.self] == nil)
    }

    @Test func fontColorAttributeIsRecorded() {
        let content = NativeCardContent.parse(html: ##"<font color="#FF0000">red</font>"##)
        #expect(run(content, containing: "red")?[NativeCardAttribute.ForegroundColor.self] == "#ff0000")
    }

    @Test func namedAndRgbColorsAreNormalized() {
        let named = NativeCardContent.parse(html: #"<font color="blue">x</font>"#)
        #expect(firstRuns(named).first?[NativeCardAttribute.ForegroundColor.self] == "#0000ff")
        let rgb = NativeCardContent.parse(html: #"<span style="color: rgb(0, 128, 255)">x</span>"#)
        #expect(firstRuns(rgb).first?[NativeCardAttribute.ForegroundColor.self] == "#0080ff")
        let rgba = NativeCardContent.parse(html: #"<span style="color: rgba(255, 0, 0, 0.5)">x</span>"#)
        #expect(firstRuns(rgba).first?[NativeCardAttribute.ForegroundColor.self] == "#ff000080")
    }

    @Test func spanBackgroundColorIsRecorded() {
        let content = NativeCardContent.parse(html: #"<span style="background-color: yellow">hi</span>"#)
        #expect(run(content, containing: "hi")?[NativeCardAttribute.BackgroundColor.self] == "#ffff00")
    }

    @Test func spanFontWeightIsRecorded() {
        let bold = NativeCardContent.parse(html: #"<span style="font-weight: bold">x</span>"#)
        #expect(firstRuns(bold).first?.inlinePresentationIntent?.contains(.stronglyEmphasized) == true)
        let numeric = NativeCardContent.parse(html: #"<span style="font-weight: 700">x</span>"#)
        #expect(firstRuns(numeric).first?.inlinePresentationIntent?.contains(.stronglyEmphasized) == true)
        let light = NativeCardContent.parse(html: #"<span style="font-weight: 600">x</span>"#)
        #expect(firstRuns(light).first?.inlinePresentationIntent?.contains(.stronglyEmphasized) != true)
    }

    @Test func fontWeightNormalOverridesBoldElement() {
        let content = NativeCardContent.parse(html: #"<b><span style="font-weight: normal">x</span></b>"#)
        #expect(firstRuns(content).first?.inlinePresentationIntent?.contains(.stronglyEmphasized) != true)
    }

    @Test func spanFontStyleItalicIsRecorded() {
        let content = NativeCardContent.parse(html: #"<span style="font-style: italic">x</span>"#)
        #expect(firstRuns(content).first?.inlinePresentationIntent?.contains(.emphasized) == true)
    }

    @Test func textDecorationIsRecorded() {
        let underline = NativeCardContent.parse(html: #"<span style="text-decoration: underline">x</span>"#)
        #expect(firstRuns(underline).first?[NativeCardAttribute.Underline.self] == true)
        let strike = NativeCardContent.parse(html: #"<span style="text-decoration: line-through">x</span>"#)
        #expect(firstRuns(strike).first?[NativeCardAttribute.Strikethrough.self] == true)
        let both = NativeCardContent.parse(html: #"<span style="text-decoration: underline line-through">x</span>"#)
        let run = firstRuns(both).first
        #expect(run?[NativeCardAttribute.Underline.self] == true)
        #expect(run?[NativeCardAttribute.Strikethrough.self] == true)
    }

    @Test func nestedFormattingMerges() {
        let content = NativeCardContent.parse(html: "<b>bold <i>both</i></b> plain")
        func hasBold(_ text: String) -> Bool {
            run(content, containing: text)?.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
        }
        func hasItalic(_ text: String) -> Bool {
            run(content, containing: text)?.inlinePresentationIntent?.contains(.emphasized) == true
        }
        #expect(hasBold("bold ") && !hasItalic("bold "))
        #expect(hasBold("both") && hasItalic("both"))
        #expect(!hasBold(" plain"))
    }

    @Test func innermostColorWins() {
        let content = NativeCardContent.parse(html: #"<font color="red"><span style="color: blue">x</span></font>"#)
        #expect(run(content, containing: "x")?[NativeCardAttribute.ForegroundColor.self] == "#0000ff")
    }

    @Test func blockStyleAppliesToWholeBlock() {
        let content = NativeCardContent.parse(html: #"<div style="color: red">a<br>b</div>"#)
        #expect(texts(content) == ["a", "b"])
        for block in content.blocks {
            guard case .text(let attributed, _) = block else { continue }
            for run in attributed.runs {
                #expect(run[NativeCardAttribute.ForegroundColor.self] == "#ff0000")
            }
        }
    }

    @Test func emphasisSurvivesAcrossBr() {
        let content = NativeCardContent.parse(html: "<b>bold<br>still</b>")
        #expect(texts(content) == ["bold", "still"])
        for block in content.blocks {
            guard case .text(let attributed, _) = block else { continue }
            #expect(attributed.runs.allSatisfy {
                $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
            })
        }
    }

    @Test func gateAndParserAgreeOnSupportedMarkup() {
        let samples = [
            "<b>x</b>", "<i>x</i>", "<u>x</u>", "<s>x</s>", "<sub>x</sub>", "<sup>x</sup>",
            "<b><i><sup>x</sup></i></b>",
            #"<font color="red">x</font>"#,
            #"<span style="color: #ff0000">x</span>"#,
            #"<span style="background-color: rgb(0, 0, 0); font-weight: 700; font-style: italic; text-decoration: underline">x</span>"#,
            #"<div style="text-align: left; color: red">x</div>"#,
        ]
        for html in samples {
            #expect(CardComplexity.isSimple(renderedFront: html, renderedBack: "", css: ""))
            #expect(!NativeCardContent.parse(html: html).blocks.isEmpty)
        }
    }
}
