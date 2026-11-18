import Testing
@testable import AmgiCardWeb

@Suite struct CardComplexityTests {
    private func isSimple(front: String, back: String = "", css: String = "") -> Bool {
        CardComplexity.isSimple(renderedFront: front, renderedBack: back, css: css)
    }

    @Test func plainTextIsSimple() {
        #expect(isSimple(front: "猫", back: "cat"))
    }

    @Test func allowlistedMarkupIsSimple() {
        #expect(isSimple(
            front: "<div><b>word</b> <i>pos</i></div>",
            back: "<div>front</div><hr><p>answer <em>example</em></p><img src=\"a.jpg\">"
        ))
    }

    @Test func soundMarkerIsSimple() {
        #expect(isSimple(front: "hello [sound:hello.mp3]"))
    }

    @Test func clozeIsComplex() {
        #expect(!isSimple(front: "x <span class=\"cloze\">[...]</span> y"))
    }

    @Test func typedAnswerIsComplex() {
        #expect(!isSimple(front: "word [[type:Back]]"))
    }

    @Test func mathJaxIsComplex() {
        #expect(!isSimple(front: #"euler \(e^{i\pi}\)"#))
        #expect(!isSimple(front: #"block \[x\]"#))
        #expect(!isSimple(front: "<anki-mathjax>x</anki-mathjax>"))
    }

    @Test func disallowedTagsAreComplex() {
        #expect(!isSimple(front: "<script>alert(1)</script>"))
        #expect(!isSimple(front: "<table><tr><td>x</td></tr></table>"))
        #expect(!isSimple(front: "<ruby>漢<rt>かん</rt></ruby>"))
        #expect(!isSimple(front: "<iframe src=\"x\"></iframe>"))
    }

    @Test func complexBackForcesWebView() {
        #expect(!isSimple(front: "fine", back: "<video src=\"x.mp4\"></video>"))
    }

    @Test func contentAffectingCSSIsComplex() {
        #expect(!isSimple(front: "x", css: ".hint { display: none; }"))
        #expect(!isSimple(front: "x", css: "@media (max-width: 400px) { .a { color: red } }"))
        #expect(!isSimple(front: "x", css: ".a { visibility: hidden }"))
        #expect(!isSimple(front: "x", css: ".a::after { content: \"!\" }"))
        #expect(!isSimple(front: "x", css: ".a { position: absolute }"))
    }

    @Test func benignCSSIsSimple() {
        #expect(isSimple(
            front: "x",
            css: ".card { font-family: serif; font-size: 30px; text-align: center; color: #333; background-color: white; }"
        ))
    }

    @Test func caseInsensitiveDetection() {
        #expect(!isSimple(front: "<SCRIPT>x</SCRIPT>"))
        #expect(!isSimple(front: "<span CLASS=\"cloze\">x</span>"))
        #expect(!isSimple(front: "x", css: ".a { DISPLAY: none }"))
    }

    // MARK: - Inline formatting the native renderer supports

    @Test func formattingTagsAreSimple() {
        for tag in ["u", "s", "strike", "del", "sub", "sup"] {
            #expect(isSimple(front: "<\(tag)>x</\(tag)>"))
        }
        #expect(isSimple(front: "<b><i><sup>x</sup></i></b>"))
    }

    @Test func supportedInlineStylesAreSimple() {
        #expect(isSimple(front: #"<span style="color: red">x</span>"#))
        #expect(isSimple(front: #"<span style="color: #ff0000">x</span>"#))
        #expect(isSimple(front: #"<span style="color: #f008">x</span>"#))
        #expect(isSimple(front: #"<span style="color: rgb(255, 0, 0)">x</span>"#))
        #expect(isSimple(front: #"<span style="color: rgba(255, 0, 0, 0.5)">x</span>"#))
        #expect(isSimple(front: #"<span style="background-color: yellow">x</span>"#))
        #expect(isSimple(front: #"<span style="font-weight: bold">x</span>"#))
        #expect(isSimple(front: #"<span style="font-weight: 700">x</span>"#))
        #expect(isSimple(front: #"<span style="font-weight: 600">x</span>"#))
        #expect(isSimple(front: #"<span style="font-style: italic">x</span>"#))
        #expect(isSimple(front: #"<span style="text-decoration: underline">x</span>"#))
        #expect(isSimple(front: #"<span style="text-decoration: line-through">x</span>"#))
        #expect(isSimple(front: #"<div style="text-align: left">x</div>"#))
        #expect(isSimple(front: #"<font color="blue">x</font>"#))
        #expect(isSimple(front: #"<SPAN STYLE="COLOR: RED">x</SPAN>"#))
    }

    @Test func unsupportedStylePropertiesAreComplex() {
        #expect(!isSimple(front: #"<span style="font-size: 30px">x</span>"#))
        #expect(!isSimple(front: #"<span style="font-family: Arial">x</span>"#))
        #expect(!isSimple(front: #"<span style="margin-left: 2em">x</span>"#))
        #expect(!isSimple(front: #"<span style="letter-spacing: 1px">x</span>"#))
        #expect(!isSimple(front: #"<div style="font-size: 2em">x</div>"#))
        #expect(!isSimple(front: #"<span style="color">x</span>"#))
    }

    @Test func unsupportedStyleValuesAreComplex() {
        #expect(!isSimple(front: #"<span style="color: notacolor">x</span>"#))
        #expect(!isSimple(front: #"<font color="bogus">x</font>"#))
        #expect(!isSimple(front: #"<span style="font-style: oblique">x</span>"#))
        #expect(!isSimple(front: #"<span style="text-decoration: overline">x</span>"#))
        #expect(!isSimple(front: #"<span style="text-align: justify">x</span>"#))
        #expect(!isSimple(front: #"<span style="font-weight: 1000">x</span>"#))
    }

    @Test func unsupportedAttributesAreComplex() {
        #expect(!isSimple(front: #"<font size="3">x</font>"#))
        #expect(!isSimple(front: #"<font face="Arial">x</font>"#))
        #expect(!isSimple(front: #"<img src="a.jpg" width="100">"#))
        #expect(!isSimple(front: "<img>"))
        #expect(!isSimple(front: #"<div dir="rtl">x</div>"#))
        #expect(!isSimple(front: #"<b onclick="x()">y</b>"#))
    }

    @Test func styleOnMediaAndSeparatorsIsComplex() {
        #expect(!isSimple(front: #"<img src="a.jpg" style="width: 100px">"#))
        #expect(!isSimple(front: #"<hr style="color: red">"#))
        #expect(!isSimple(front: #"<br style="clear: both">"#))
    }

    @Test func benignAttributesAreSimple() {
        #expect(isSimple(front: #"<hr id="answer">"#))
        #expect(isSimple(front: #"<img src="a.jpg" alt="a cat">"#))
        #expect(isSimple(front: #"<div align="right">x</div>"#))
        #expect(!isSimple(front: #"<div align="justify">x</div>"#))
        #expect(isSimple(front: #"<span class="hint">x</span>"#))
    }
}
