import UIKit
import XCTest
@testable import LxTerm

@MainActor
final class TerminalPinchTests: XCTestCase {
    private final class WindowProbe: UIView {
        var detached = false
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { detached = true }
        }
    }

    func testPinchDoesNotDetachTheFocusedTerminal() async throws {
        let deadline = Date().addingTimeInterval(60)
        while Store.shared?.current?.view.window == nil, Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let session = try XCTUnwrap(Store.shared?.current)
        let terminal = session.view
        let saved = Settings.fontSize
        let probe = WindowProbe()
        terminal.addSubview(probe)
        defer { probe.removeFromSuperview(); Settings.fontSize = saved }
        XCTAssertNotNil(probe.window)
        if !terminal.isFirstResponder { XCTAssertTrue(terminal.becomeFirstResponder()) }
        session.updatePinch(.began, scale: 1)
        session.updatePinch(.changed, scale: 1.5)
        try await Task.sleep(nanoseconds: 150_000_000)
        session.updatePinch(.ended, scale: 0.75)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertFalse(probe.detached)
        XCTAssertTrue(terminal.isFirstResponder)
    }

    func testContinuousPinchReversesAndCommitsOnce() {
        let saved = Settings.fontSize
        defer { Settings.fontSize = saved }
        Settings.fontSize = 13
        let session = Session(), other = Session()
        let terminal = session.view, second = other.view
        let accessory = terminal.inputAccessoryView
        let initialColumns = terminal.getTerminal().cols

        session.updatePinch(.began, scale: 1)
        let steps: [(Double, CGFloat)] = [(1.02, 13), (1.1, 14), (1.5, 20), (3, 28),
                                          (1.8, 23), (1, 13), (0.8, 10), (0.4, 8)]
        for (scale, expected) in steps {
            session.updatePinch(.changed, scale: scale)
            XCTAssertEqual(terminal.font.pointSize, expected)
            XCTAssertTrue(terminal.inputAccessoryView === accessory)
            XCTAssertEqual(Settings.fontSize, 13)
            XCTAssertEqual(second.font.pointSize, 13)
        }
        XCTAssertGreaterThan(terminal.getTerminal().cols, initialColumns)
        session.updatePinch(.ended, scale: 1.4)
        XCTAssertEqual(Settings.fontSize, 18)
        XCTAssertEqual(terminal.font.pointSize, 18)
        XCTAssertEqual(second.font.pointSize, 18)
        XCTAssertLessThan(terminal.getTerminal().cols, initialColumns)

        session.updatePinch(.began, scale: 1)
        session.updatePinch(.changed, scale: 0.5)
        XCTAssertEqual(terminal.font.pointSize, 9)
        session.updatePinch(.cancelled, scale: 0.5)
        XCTAssertEqual(terminal.font.pointSize, 18)
        XCTAssertEqual(Settings.fontSize, 18)
    }
}
