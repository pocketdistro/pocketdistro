import SwiftTerm
import UIKit
import XCTest
@testable import LxTerm

@MainActor
final class ClipboardTests: XCTestCase {
    private func waitUntil(_ predicate: () -> Bool) async throws {
        let end = Date().addingTimeInterval(60)
        while !predicate() {
            guard Date() < end else { throw WaitError.timedOut }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private enum WaitError: Error { case timedOut }

    func testPastePreservesTextAndSelectionCanBeCopied() async throws {
        try await waitUntil { Store.shared?.current?.handle != nil }
        let session = try XCTUnwrap(Store.shared?.current)
        let view = session.view
        try await waitUntil { view.window != nil }
        if !view.isFirstResponder { XCTAssertTrue(view.becomeFirstResponder()) }
        session.sendKeys(Array("printf 'READY-%s\\n' terminal\r".utf8))
        try await waitUntil { session.tail(8192).contains("READY-terminal") }
        let bar = try XCTUnwrap(view.inputAccessoryView as? KeyBar)
        func find(_ v: UIView) -> UIButton? {
            if let b = v as? UIButton { return b.accessibilityLabel == String(localized: "Paste") ? b : nil }
            return v.subviews.lazy.compactMap(find).first
        }
        let paste = try XCTUnwrap(find(bar))
        XCTAssertNotNil(paste.menu)

        session.sendKeys(Array("v='ab".utf8))
        UIPasteboard.general.string = "“中文”—"
        paste.sendActions(for: .primaryActionTriggered)
        session.sendKeys(Array("'\rprintf 'RESULT=%s\\n' \"$v\"\r".utf8))
        let expected = "RESULT=ab“中文”—"
        try await waitUntil { session.tail(8192).contains(expected) }
        try await waitUntil {
            view.selectAll(nil)
            if view.getSelection()?.contains(expected) == true { return true }
            view.copy(nil)                                         // (selected before it was drawn, and a selection stops the screen: undone, tried again)
            return false
        }
        view.copy(nil)
        XCTAssertTrue(UIPasteboard.general.string?.contains(expected) == true)
        XCTAssertNil(view.getSelection())
    }

    /// A held word stays selected while programs print and the keyboard comes and goes; what was
    /// printed meanwhile appears afterwards. Also far up in the scrollback, and dragged further.
    func testSelectionStays() async throws {
        try await waitUntil { Store.shared?.current?.handle != nil }
        let session = try XCTUnwrap(Store.shared?.current)
        let view = try XCTUnwrap(session.view as? ShellTerminalView), t = view.getTerminal()
        try await waitUntil { view.window != nil }
        if !view.isFirstResponder { XCTAssertTrue(view.becomeFirstResponder()) }
        session.sendKeys(Array("clear; seq -f 'line-%g/path.txt tail' 300; echo END-$((1+1))\r".utf8))
        try await waitUntil { session.tail(512).contains("END-2") }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let f = view.getOptimalFrameSize(), h = f.height / CGFloat(t.rows), w = f.width / CGFloat(t.cols)
        func text(_ row: Int) -> String { t.getText(start: Position(col: 0, row: row), end: Position(col: t.cols, row: row)) }
        let last = Int(view.contentSize.height / h)
        for want in ["line-7/path.txt", "line-290/path.txt"] {
            let row = try XCTUnwrap((0..<last).first { text($0).hasPrefix(want + " ") }, want)
            let p = CGPoint(x: 3.5 * w, y: (CGFloat(row) + 0.5) * h)
            view.holding(.began, p)
            XCTAssertEqual(view.getSelection(), want)
            view.holding(.ended, p)
            _ = view.resignFirstResponder()
            try await Task.sleep(nanoseconds: 1_500_000_000)
            XCTAssertEqual(view.getSelection(), want, "the keyboard went")
            _ = view.becomeFirstResponder()
            try await Task.sleep(nanoseconds: 1_500_000_000)
            XCTAssertEqual(view.getSelection(), want, "the keyboard came")
            view.copy(nil)
            XCTAssertEqual(UIPasteboard.general.string, want)
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        // dragged on to the next line; output meanwhile waits, and comes
        session.sendKeys(Array("clear; echo first second; echo third fourth; sleep 4; echo LATE-$((2+3))\r".utf8))
        try await waitUntil { session.tail(64).contains("third fourth") }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let rows = Int(view.contentSize.height / h)
        let row = try XCTUnwrap((0..<rows).last { text($0).hasPrefix("first second") })
        view.holding(.began, CGPoint(x: 8.5 * w, y: (CGFloat(row) + 0.5) * h))
        view.holding(.changed, CGPoint(x: 4.5 * w, y: (CGFloat(row) + 1.5) * h))
        view.holding(.ended, CGPoint(x: 4.5 * w, y: (CGFloat(row) + 1.5) * h))
        XCTAssertEqual(view.getSelection(), "second\nthird")
        try await waitUntil { session.tail(64).contains("LATE-5") }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertEqual(view.getSelection(), "second\nthird", "something was printed")
        XCTAssertFalse((0..<Int(view.contentSize.height / h)).contains { text($0).hasPrefix("LATE-5") })
        view.dropSelection()
        try await waitUntil { (0..<Int(view.contentSize.height / h)).contains { text($0).hasPrefix("LATE-5") } }
    }
}
