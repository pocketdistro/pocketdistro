import Darwin
import XCTest
@testable import LxTerm

@MainActor
final class NativeSessionTests: XCTestCase {
    private func waitFor(_ condition: () -> Bool, seconds: Int = 10) async throws {
        let end = ContinuousClock.now + .seconds(seconds)
        while !condition() {
            if ContinuousClock.now >= end { throw NSError(domain: "Timed out waiting for test condition", code: 1) }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private func waitForShell() async throws {
        try await waitFor({ Store.shared?.current?.handle != nil }, seconds: 90)
    }

    func testHeadlessReleasesQuickExitsAndTimeouts() async throws {
        try await waitForShell()
        for i in 0..<16 {
            let result = try await Headless.run("printf '%s' output-\(i)", root: nil, seconds: 10)
            XCTAssertEqual(result, "output-\(i)")
        }
        let text = try await Headless.run("cat", root: nil, seconds: 10, input: "first\nsecond\n")
        XCTAssertEqual(text, "first\nsecond")
        let tmp = Store.rootDir.appendingPathComponent("tmp")
        func inputs() throws -> Set<String> {
            Set(try FileManager.default.contentsOfDirectory(atPath: tmp.path).filter { $0.hasPrefix("lxterm-input-") })
        }
        let initial = try inputs()
        let timed = try await Headless.run("sleep 30; echo unexpected", root: nil, seconds: 0, input: "discard")
        XCTAssertFalse(timed.isEmpty)
        XCTAssertFalse(timed.contains("unexpected"))
        XCTAssertEqual(try inputs(), initial)
        do {
            _ = try await Headless.run("true", root: tmp.appendingPathComponent(UUID().uuidString).path, seconds: 1)
            XCTFail("Started in a missing root")
        } catch is IntentFailure {}
        let after = try await Headless.run("echo after", root: nil, seconds: 10)
        XCTAssertEqual(after, "after")
    }

    func testAgentPipeReleasesItsContextOnExitAndClose() async throws {
        try await waitForShell()
        var ready = false, ended = false, answer: Int?
        weak var weakPipe: AgentPipe?
        do {
            let pipe = AgentPipe()
            weakPipe = pipe
            XCTAssertTrue(pipe.open("echo POCKET-READY; echo '{\"ok\":42}'", root: nil, ready: {
                ready = true
            }, messages: { messages in answer = messages.last?["ok"] as? Int }, ended: { ended = true }))
            try await waitFor { ended }
            XCTAssertTrue(ready)
            XCTAssertEqual(answer, 42)
        }
        try await waitFor { weakPipe == nil }
        ready = false
        do {
            let pipe = AgentPipe()
            weakPipe = pipe
            XCTAssertTrue(pipe.open("echo POCKET-READY; read message; sleep 10", root: nil,
                                    ready: { ready = true }, messages: { _ in }, ended: {}))
            try await waitFor { ready }
            pipe.send(["payload": String(repeating: "x", count: 80_000)])
            pipe.close()
            pipe.close()
        }
        try await waitFor { weakPipe == nil }
    }
}
