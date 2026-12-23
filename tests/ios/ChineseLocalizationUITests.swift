import XCTest

@MainActor
final class ChineseLocalizationUITests: XCTestCase {
    func testSettingsInBothChineseLocalizations() {
        continueAfterFailure = false
        let app = XCUIApplication()
        for (language, locale, title, done) in [
            ("zh-Hans", "zh_CN", "设置", "完成"),
            ("zh-Hant", "zh_TW", "設定", "完成")
        ] {
            app.launchArguments = ["-AppleLanguages", "(\(language))", "-AppleLocale", locale, "-cursorBlink", "NO"]
            app.launch()
            XCTAssertTrue(app.buttons["更多"].waitForExistence(timeout: 90))
            app.buttons["更多"].tap()
            let settings = app.buttons["gearshape"]
            XCTAssertTrue(settings.waitForExistence(timeout: 5))
            XCTAssertEqual(settings.label, title)
            settings.tap()
            XCTAssertTrue(app.buttons[done].waitForExistence(timeout: 10))
            app.terminate()
        }
    }
}
