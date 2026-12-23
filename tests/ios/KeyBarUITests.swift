import XCTest

@MainActor
final class KeyBarUITests: XCTestCase {
    private let app = XCUIApplication()

    private func launch(extraArguments: [String] = []) {
        continueAfterFailure = false
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-cursorBlink", "NO"] + extraArguments
        app.launch()
        XCTAssertTrue(app.buttons["More"].waitForExistence(timeout: 90))
    }

    private func showKeyboard() {
        if !app.buttons["Hide keyboard"].waitForExistence(timeout: 3) {
            app.buttons["Show or hide the keyboard"].tap()
        }
        XCTAssertTrue(app.buttons["Hide keyboard"].waitForExistence(timeout: 5))
        // iOS's own note about sliding on the keys, once on a new device: it covers the key row
        let note = app.buttons["Continue"]
        if note.waitForExistence(timeout: 3) { note.tap(); _ = note.waitForNonExistence(timeout: 5) }
    }

    private func picture(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways
        add(a)
    }

    func testArrowHoldRepeatsAndTapMovesOnce() {
        launch(extraArguments: ["-keyBarHomeEnd", "NO", "-keyBarStacked", "NO"])
        showKeyboard()
        app.typeText("=1234567890")
        picture("1-typed")
        app.buttons["Left arrow"].press(forDuration: 4)   // (stops at the start of the line; a busy simulator repeats slowly)
        picture("2-held")
        app.typeText("v\nv=${v}.")
        picture("3-second")
        app.buttons["Left arrow"].tap()
        app.typeText("X\necho RESULT=$v\n")
        picture("4-result")
        app.buttons["More"].tap()
        app.buttons["magnifyingglass"].tap()
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText("RESULT=1234567890X.")
        picture("5-search")
        XCTAssertTrue(app.buttons["RESULT=1234567890X."].firstMatch.waitForExistence(timeout: 5))
    }

    func testRowPositionsAndPersistence() {
        executionTimeAllowance = 300
        for enableStacking in [true, false] {
            launch()
            app.buttons["More"].tap()
            XCTAssertTrue(app.buttons["gearshape"].waitForExistence(timeout: 5))
            app.buttons["gearshape"].tap()
            let switchControl = app.switches["Stack toolbar in two rows"]
            XCTAssertTrue(switchControl.waitForExistence(timeout: 5))
            if !enableStacking { XCTAssertEqual(switchControl.value as? String, "1") }
            let value = enableStacking ? "1" : "0"
            if switchControl.value as? String != value {
                switchControl.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            }
            XCTAssertEqual(switchControl.value as? String, value)
            app.buttons["Done"].tap()
            showKeyboard()
            let esc = app.buttons["Esc"], hide = app.buttons["Hide keyboard"]
            XCTAssertTrue(esc.isHittable)
            XCTAssertTrue(hide.isHittable)
            if enableStacking {
                let pipe = app.buttons["|"]
                XCTAssertTrue(pipe.isHittable)
                XCTAssertGreaterThan(hide.frame.midY - esc.frame.midY, 30)
                XCTAssertEqual(pipe.frame.midY, hide.frame.midY, accuracy: 2)
            } else {
                XCTAssertEqual(esc.frame.midY, hide.frame.midY, accuracy: 2)
            }
            app.terminate()
        }
    }
}
