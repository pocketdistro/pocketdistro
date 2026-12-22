import XCTest

@MainActor
final class ClipboardUITests: XCTestCase {
    private let app = XCUIApplication()

    private func launch(language: String, locale: String) {
        continueAfterFailure = false
        app.launchArguments = ["-AppleLanguages", "(\(language))", "-AppleLocale", locale, "-cursorBlink", "NO"]
        app.launch()
    }

    private func showKeyboard(paste: String, toggle: String) {
        if !app.buttons[paste].waitForExistence(timeout: 3) {
            app.buttons[toggle].tap()
        }
        XCTAssertTrue(app.buttons[paste].waitForExistence(timeout: 5))
    }

    // Search the shell's actual output, then copy the matching line from the results.
    private func copyOutput(_ text: String) {
        app.buttons["More"].tap()
        app.buttons["magnifyingglass"].tap()
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText(text)
        let match = app.buttons[text].firstMatch
        XCTAssertTrue(match.waitForExistence(timeout: 5))
        match.tap()
        // The search field takes over the navigation bar while editing.
        if !app.buttons["Done"].exists { app.buttons["Close"].tap() }
        app.buttons["Done"].tap()
        showKeyboard(paste: "Paste", toggle: "Show or hide the keyboard")
    }

    func testPasteAndCopyFromTheKeyBar() {
        launch(language: "en", locale: "en_US")
        XCTAssertTrue(app.buttons["gearshape"].waitForExistence(timeout: 90))
        showKeyboard(paste: "Paste", toggle: "Show or hide the keyboard")
        app.typeText("v=1234567890X.\necho RESULT=$v\n")
        copyOutput("RESULT=1234567890X.")
        // The copied line is a shell assignment. Paste it, execute it, and inspect its value.
        app.buttons["Paste"].tap()
        app.typeText("\necho PASTED=$RESULT\n")
        copyOutput("PASTED=1234567890X.")
        let paste = app.buttons["Paste"]
        paste.press(forDuration: 0.8)
        app.buttons["Select All Output"].tap()
        XCTAssertFalse(paste.waitForExistence(timeout: 1))         // (it copies now)
        copyKey.tap()
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
    }

    /// The Paste key while text is selected (the menu over the text has a Copy too).
    private var copyKey: XCUIElement { app.buttons.matching(identifier: "Copy").allElementsBoundByIndex.max { $0.frame.minY < $1.frame.minY }! }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// Touch and hold selects the word, also with the keyboard away and while something prints.
    func testHoldingAWordSelectsAndCopiesIt() {
        launch(language: "en", locale: "en_US")
        XCTAssertTrue(app.buttons["gearshape"].waitForExistence(timeout: 90))
        showKeyboard(paste: "Paste", toggle: "Show or hide the keyboard")
        app.typeText("clear; (while sleep 1; do echo tick; done) & for i in 1 2 3 4 5 6; do echo /usr/share/word-1.txt; done\n")
        let terminal = app.descendants(matching: .any)["terminal"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        sleep(4)
        app.buttons["Hide keyboard"].tap()
        sleep(2)
        let top = terminal.coordinate(withNormalizedOffset: .zero)
        top.withOffset(CGVector(dx: 60, dy: 75)).press(forDuration: 0.8)
        sleep(4)                                                   // (the keyboard comes, ticks are printed)
        shot("held")
        XCTAssertFalse(app.buttons["Paste"].exists && !app.buttons["Copy"].exists)
        copyKey.tap()
        XCTAssertTrue(app.buttons["Paste"].waitForExistence(timeout: 5))
        app.typeText("\nclear; echo GOT=")
        app.buttons["Paste"].tap()
        app.typeText("\n")
        sleep(2)
        shot("pasted")
        copyOutput("GOT=/usr/share/word-1.txt")
    }
}
