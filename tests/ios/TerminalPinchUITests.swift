import XCTest

@MainActor
final class TerminalPinchUITests: XCTestCase {
    func testOnePinchChangesSeveralSizesWithTheKeyboardOpen() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-keyBarStacked", "YES", "-cursorBlink", "NO"]
        app.launch()
        let terminal = app.descendants(matching: .any).matching(identifier: "terminal").firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 90))
        let hide = app.buttons["Hide keyboard"]
        let slider = app.sliders.firstMatch
        func settings() {                                          // (in the menu)
            app.buttons["More"].tap()
            XCTAssertTrue(app.buttons["gearshape"].waitForExistence(timeout: 5))
            app.buttons["gearshape"].tap()
        }
        func pinch(_ scale: CGFloat) -> CGFloat {
            if !hide.waitForExistence(timeout: 3) { app.buttons["Show or hide the keyboard"].tap() }
            XCTAssertTrue(hide.waitForExistence(timeout: 5))
            let y = hide.frame.midY
            terminal.pinch(withScale: scale, velocity: scale > 1 ? 1 : -1)
            XCTAssertTrue(hide.isHittable)
            XCTAssertEqual(hide.frame.midY, y, accuracy: 2)
            settings()
            XCTAssertTrue(slider.waitForExistence(timeout: 5))
            return slider.normalizedSliderPosition
        }

        // The slider spans 20 points. A cancelled pinch used to stop after one or two.
        settings()
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        slider.adjust(toNormalizedSliderPosition: 0.25)
        let start = slider.normalizedSliderPosition
        app.buttons["Done"].tap()
        let larger = pinch(2)
        XCTAssertGreaterThan(larger - start, 0.15)
        app.buttons["Done"].tap()
        let smaller = pinch(0.5)
        XCTAssertGreaterThan(larger - smaller, 0.15)
        slider.adjust(toNormalizedSliderPosition: start)
    }
}
