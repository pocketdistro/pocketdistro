import XCTest
@testable import LxTerm

@MainActor
final class AgentTests: XCTestCase {
    func testWorkThatWasCutOff() {
        let tab = "test-" + UUID().uuidString
        XCTAssertNil(AgentWork.cut(tab))
        AgentWork.note(tab, program: "claude", atPrompt: false) { "/root/my project" }
        AgentWork.note(tab, program: "git", atPrompt: false) { "/" }           // (something it started)
        let c = AgentWork.cut(tab)
        XCTAssertEqual(c, .init(agent: "claude", folder: "/root/my project"))
        XCTAssertEqual(c.map(AgentWork.command), "cd '/root/my project' && claude --continue")
        AgentWork.note(tab, program: "bash", atPrompt: true) { nil }           // (it ended)
        XCTAssertNil(AgentWork.cut(tab))
        AgentWork.note(tab, program: "codex", atPrompt: false) { nil }
        XCTAssertEqual(AgentWork.cut(tab).map(AgentWork.command), "cd '/root' && codex resume --last")
        AgentWork.forget(tab)
        XCTAssertNil(AgentWork.cut(tab))
    }

    func testDictationSetting() {
        func v(_ s: String) -> AgentWork.Voice { AgentWork.voice(Data(s.utf8)) }
        XCTAssertEqual(AgentWork.voice(nil), .off)
        XCTAssertEqual(v("{}"), .off)
        XCTAssertEqual(v("not json"), .off)
        XCTAssertEqual(v(#"{"voice":{"enabled":false,"mode":"tap"}}"#), .off)
        XCTAssertEqual(v(#"{"voice":{"enabled":true,"mode":"hold"}}"#), .other)
        XCTAssertEqual(v(#"{"voice":{"enabled":true,"mode":"tap"}}"#), .tap)
    }

    func testMicrophoneKeyIsHiddenUntilItIsOfUse() throws {
        let bar = try XCTUnwrap(Session().view.inputAccessoryView as? KeyBar)
        func mic(_ v: UIView) -> UIView? { v.accessibilityLabel == String(localized: "Dictate to Claude Code") ? v : v.subviews.lazy.compactMap(mic).first }
        let key = try XCTUnwrap(mic(bar))
        XCTAssertTrue(key.isHidden)
        bar.setMicrophone(true)
        XCTAssertFalse(key.isHidden)
        bar.setMicrophone(false)
        XCTAssertTrue(key.isHidden)
    }

    func testWindowsKeepToOneSideOfTheFold() {
        let desk = Desktop.shared, before = desk.windows
        defer { desk.windows = before }
        desk.windows = ["/a", "/b", "/c"].map { Desktop.Window(kind: .files($0), frame: .zero) }
        let ids = desk.windows.map(\.id), area = CGSize(width: 900, height: 640)
        let laptop = Fold(frame: CGRect(x: 0, y: 310, width: 900, height: 20), active: true)
        XCTAssertTrue(laptop.across)
        XCTAssertEqual(desk.foldedPlace(ids[2], laptop, area), CGRect(x: 0, y: 0, width: 900, height: 310))
        XCTAssertEqual(desk.foldedPlace(ids[1], laptop, area), CGRect(x: 0, y: 330, width: 900, height: 310))
        XCTAssertEqual(desk.foldedPlace(ids[1], laptop, CGSize(width: 900, height: 280)).height, 0)     // (the keyboard is up)
        XCTAssertEqual(desk.foldedPlace(ids[2], laptop, CGSize(width: 900, height: 280)).height, 280)
        let book = Fold(frame: CGRect(x: 440, y: 0, width: 20, height: 640), active: true)
        let left = CGRect(x: 0, y: 0, width: 440, height: 640), right = CGRect(x: 460, y: 0, width: 440, height: 640)
        XCTAssertEqual(desk.foldedPlace(ids[1], book, area), left)
        XCTAssertEqual(desk.foldedPlace(ids[2], book, area), right)
        desk.focus(ids[1], keyboard: false)                                      // (a tap in the left one: nothing changes places)
        XCTAssertEqual(desk.foldedPlace(ids[1], book, area), left)
        XCTAssertEqual(desk.foldedPlace(ids[2], book, area), right)
    }

    func testTrackpadIsExactWhenSlow() {
        XCTAssertEqual(TrackPad.Pad.gain(0), 1)
        XCTAssertEqual(TrackPad.Pad.gain(60), 1)
        XCTAssertGreaterThan(TrackPad.Pad.gain(600), 2)
        XCTAssertEqual(TrackPad.Pad.gain(100_000), 3)
    }
}
