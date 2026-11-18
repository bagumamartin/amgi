import XCTest

/// Exploratory audit for the UI-polish pass: walks Library, Browse, the note
/// editor, and review on a throwaway fixture collection, attaching a
/// screenshot (and, where useful, the element tree) at every step. Soft by
/// design — it records what the device shows rather than asserting layout.
@MainActor
final class PolishAuditUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment["AMGI_IN_MEMORY_KEYCHAIN"] = "1"
        app.launchEnvironment["AMGI_UI_FIXTURE"] = "polish-audit"
        app.launch()
        _ = app.wait(for: .runningForeground, timeout: 20)
    }

    private func snap(_ name: String, tree: Bool = false) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
        if tree {
            let dump = XCTAttachment(string: app.debugDescription)
            dump.name = "\(name) (tree)"
            dump.lifetime = .keepAlways
            add(dump)
        }
    }

    private func tapIfExists(_ element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        guard element.waitForExistence(timeout: timeout), element.isHittable else { return false }
        element.tap()
        return true
    }

    /// Taps a control by label whether it is a button (iPhone tab bar), a
    /// sidebar cell (iPad), or plain text.
    @discardableResult
    private func tapLabel(_ label: String, timeout: TimeInterval = 3) -> Bool {
        tapIfExists(app.buttons[label].firstMatch, timeout: timeout)
            || tapIfExists(app.cells[label].firstMatch, timeout: 1)
            || tapIfExists(app.staticTexts[label].firstMatch, timeout: 1)
    }

    /// `</>` sits at the far end of the scrolling format strip on iPhone;
    /// swipe the strip until it is on screen.
    private func toggleHTMLSource() {
        let source = app.buttons["HTML source"].firstMatch
        guard source.waitForExistence(timeout: 2) else { return }
        // Drag along the strip's own row: any one button may already have
        // scrolled off screen.
        for _ in 0..<3 where !source.isHittable {
            let row = source.frame.midY / app.frame.height
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: row))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: row)))
        }
        snap("Strip scrolled", tree: true)
        source.tap()
    }

    func testAuditWalkthrough() {
        sleep(3)
        snap("01 launch", tree: true)

        // Browse → Add Note.
        tapLabel("Browse")
        sleep(2)
        snap("02 browse", tree: true)

        tapLabel("All decks")
        sleep(2)
        snap("02b all decks", tree: true)

        let add = app.buttons.matching(NSPredicate(format: "label IN %@", ["Add", "Add Note", "New Note", "Add or import"])).firstMatch
        if tapIfExists(add) {
            sleep(1)
            snap("03 add menu", tree: true)
            _ = tapIfExists(app.buttons["Add Note"].firstMatch, timeout: 2)
        }
        sleep(2)
        snap("04 add note", tree: true)

        // Type into the first field and exercise formatting + undo/redo —
        // the reported crash path.
        let field = app.textViews.firstMatch
        guard tapIfExists(field) else { return }
        // Scripts the way a formula is typed: style on at the caret, the
        // digit, style off — so only the digit is raised or lowered. The
        // MathJax checks typesetting in preview and review.
        field.typeText("H")
        _ = tapIfExists(app.buttons["Subscript"].firstMatch, timeout: 2)
        field.typeText("2")
        _ = tapIfExists(app.buttons["Subscript"].firstMatch, timeout: 2)
        field.typeText("O and E=mc")
        _ = tapIfExists(app.buttons["Superscript"].firstMatch, timeout: 2)
        field.typeText("2")
        _ = tapIfExists(app.buttons["Superscript"].firstMatch, timeout: 2)
        field.typeText(#" test \(x^2 + \mathrm{NaNO}_{2}\)"#)
        sleep(1)
        snap("05 typed", tree: true)

        for label in ["Bold", "Italic", "Underline", "Strikethrough"] {
            field.press(forDuration: 1.0)
            _ = tapIfExists(app.menuItems["Select All"].firstMatch, timeout: 2)
            if !tapIfExists(app.buttons[label].firstMatch, timeout: 2) {
                // Some formats live behind the toolbar's overflow menu.
                _ = tapIfExists(app.buttons["Format"].firstMatch, timeout: 1)
                _ = tapIfExists(app.buttons[label].firstMatch, timeout: 2)
            }
            snap("06 after \(label)")
        }
        // Formatting inside a list item, then text colour — paragraph styles
        // must survive inline toggles.
        _ = tapIfExists(app.buttons["Bulleted list"].firstMatch, timeout: 2)
        snap("06b list", tree: true)
        field.press(forDuration: 1.0)
        _ = tapIfExists(app.menuItems["Select All"].firstMatch, timeout: 2)
        _ = tapIfExists(app.buttons["Bold"].firstMatch, timeout: 2)
        snap("06c list+bold")
        for index in 0..<6 {
            _ = tapIfExists(app.buttons["Undo"].firstMatch, timeout: 1)
            snap("07 undo \(index)")
        }
        for index in 0..<6 {
            _ = tapIfExists(app.buttons["Redo"].firstMatch, timeout: 1)
            snap("08 redo \(index)")
        }
        snap("09 editor end", tree: true)
        XCTAssertEqual(app.state, .runningForeground, "App crashed during formatting/undo")

        // Save, then study it and open the editor from review — the user's
        // HTML-source crash repro (undo registration unbalanced there).
        _ = tapIfExists(app.buttons["Add"].firstMatch, timeout: 2)
        sleep(1)
        _ = tapIfExists(app.buttons["Done"].firstMatch, timeout: 2)
        sleep(1)
        // The saved note in Browse's preview: its MathJax must typeset, not
        // show the raw \( … \) source.
        let saved = app.otherElements.matching(NSPredicate(format: "label CONTAINS %@", "NaNO")).firstMatch
        if tapIfExists(saved, timeout: 3) {
            sleep(1)
            _ = tapIfExists(app.buttons["Preview"].firstMatch, timeout: 2)
            sleep(3)
            snap("09b preview math")
        }
        // Below Browse's landing screen the tab bar is hidden; back out.
        for _ in 0..<3 where !app.buttons["Study"].firstMatch.isHittable {
            _ = tapIfExists(app.navigationBars.buttons["BackButton"].firstMatch, timeout: 2)
            sleep(1)
        }
        tapLabel("Study")
        sleep(2)
        snap("10 study", tree: true)
        let study = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Start")).firstMatch
        // On iPhone the CTA starts under the floating Ask AI row; a tap at
        // its centre would open the assistant instead.
        app.swipeUp()
        sleep(1)
        _ = tapIfExists(study, timeout: 3)
        sleep(3)
        snap("11 review", tree: true)
        _ = tapIfExists(app.buttons["Show Answer"].firstMatch, timeout: 2)
        sleep(1)
        snap("11b answer", tree: true)
        _ = tapIfExists(app.buttons["Edit Note"].firstMatch, timeout: 5)
        sleep(2)
        snap("12 review editor", tree: true)
        if tapIfExists(app.textViews.firstMatch) {
            toggleHTMLSource()
            sleep(2)
            snap("13 source view", tree: true)
            toggleHTMLSource()
            sleep(1)
            snap("14 back to rich")
        }
        XCTAssertEqual(app.state, .runningForeground, "App crashed toggling HTML source from review")
    }
}
