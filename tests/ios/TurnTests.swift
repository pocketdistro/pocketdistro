import XCTest

/// Not a test: lays the simulator on its side for the App Store's iPad pictures (scripts/sim-showcase.sh).
final class TurnTests: XCTestCase {
    /// An iPhone Duo's large display upright: the fold runs across it.
    @MainActor func testUpright() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TURN"] == "upright", "only for the pictures")
        let app = XCUIApplication()
        app.launch()
        for o: UIDeviceOrientation in [.portrait, .landscapeLeft, .landscapeRight, .portraitUpsideDown] {
            XCUIDevice.shared.orientation = o
            Thread.sleep(forTimeInterval: 4)
            let f = app.windows.firstMatch.frame
            print("orientation \(o.rawValue): \(f.size)")
            if f.height > f.width { return }
        }
        XCTFail("never upright")
    }

    func testTurn() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TURN"] == "1", "only for the pictures")
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 3)
    }
}
