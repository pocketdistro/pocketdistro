import XCTest

/// Not a test: lays the simulator on its side for the App Store's iPad pictures (scripts/sim-showcase.sh).
final class TurnTests: XCTestCase {
    func testTurn() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TURN"] == "1", "only for the pictures")
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 3)
    }
}
