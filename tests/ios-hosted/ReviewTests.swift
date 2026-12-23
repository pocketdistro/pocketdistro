import XCTest
@testable import LxTerm

/// What the full reading of the code changed: the editor's unsaved text, accounts under a
/// ready-made program, output faster than the screen, a stopped installation.
@MainActor
final class ReviewTests: XCTestCase {
    private struct TimedOut: Error { let what: String }
    private func waitUntil(_ what: String, _ seconds: Double = 90, _ f: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !f() {
            guard Date() < end else { throw TimedOut(what: what) }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private func place(_ name: String) throws -> (String, URL) {
        let p = "debian:/root/review-" + name, u = LinuxPath.host(p)
        try? FileManager.default.removeItem(at: u)
        return (p, u)
    }

    /// `clear` after more output than fits: the prompt is on the screen, not above what is shown.
    func testClearAfterLongOutputShowsThePrompt() async throws {
        try await waitUntil("a shell") { Store.shared?.current?.handle != nil }
        let s = try XCTUnwrap(Store.shared?.current), v = s.view, t = v.getTerminal()
        var rows: CGFloat { CGFloat(t.buffer.yDisp) * v.getOptimalFrameSize().height / CGFloat(t.rows) }
        for c in "seq 300\r".utf8 { s.sendKeys([c]) }
        try await waitUntil("the numbers") { t.buffer.yDisp > 150 && s.waiting == 0 }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertEqual(v.contentOffset.y, rows, accuracy: 60)
        for c in "clear\r".utf8 { s.sendKeys([c]) }
        try await waitUntil("an empty scrollback") { t.buffer.yDisp == 0 }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertLessThan(v.contentOffset.y, 60, "the screen shows where the scrollback was")
        // without the app's own step the view stays where it was (once this fails, SwiftTerm does it itself)
        v.feed(text: (1...300).map { "\($0)\r\n" }.joined() + "\u{1b}[H\u{1b}[2J\u{1b}[3J")
        print("SwiftTerm alone after clear: offset \(v.contentOffset.y), row \(t.buffer.yDisp)")
        (v as? ShellTerminalView)?.followClear()
        XCTAssertLessThan(v.contentOffset.y, 60)
    }

    func testEditorKeepsWhatWasTyped() async throws {
        try await waitUntil("a shell") { Store.shared?.current?.handle != nil }
        let (p, u) = try place("draft.txt")
        try Data("one\n".utf8).write(to: u)
        let a = TextFile(p)
        XCTAssertTrue(a.readable)
        a.text = "one\ntwo\n"
        a.keepDraft()
        let b = TextFile(p)                                        // (as after iOS ended the app)
        XCTAssertEqual(b.text, "one\ntwo\n")
        XCTAssertTrue(b.unsaved)
        XCTAssertFalse(b.changedOutside)
        XCTAssertTrue(b.save())
        XCTAssertEqual(try String(contentsOf: u, encoding: .utf8), "one\ntwo\n")
        XCTAssertEqual(TextFile(p).unsaved, false)

        // a program wrote the file since: said, not written over
        b.text = "mine\n"
        try Data("theirs\n".utf8).write(to: u)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: u.path)
        XCTAssertFalse(b.save())
        XCTAssertTrue(b.changedOutside)
        XCTAssertEqual(try String(contentsOf: u, encoding: .utf8), "theirs\n")
        XCTAssertTrue(b.save())                                    // (asked again: yes)
        XCTAssertEqual(try String(contentsOf: u, encoding: .utf8), "mine\n")

        // renamed in a Files window
        let (q, v) = try place("renamed.txt")
        try FileManager.default.moveItem(at: u, to: v)
        b.moved(to: q)
        b.text = "after\n"
        XCTAssertTrue(b.save())
        XCTAssertEqual(try String(contentsOf: v, encoding: .utf8), "after\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: u.path))
    }

    func testEditorRefusesWhatItCannotHold() throws {
        let (p, u) = try place("large.txt")
        FileManager.default.createFile(atPath: u.path, contents: nil)
        let h = try FileHandle(forWritingTo: u)
        try h.truncate(atOffset: 3 << 30)                          // (3 GB, none of it on the disk)
        try h.close()
        XCTAssertFalse(TextFile(p).readable)
        try FileManager.default.removeItem(at: u)
        let (f, w) = try place("fifo")
        XCTAssertEqual(mkfifo(w.path, 0o600), 0)
        XCTAssertFalse(TextFile(f).readable)                       // (and does not wait for a writer)
        try FileManager.default.removeItem(at: w)
    }

    /// A ready-made archive brings its own /etc/passwd: the person's accounts stay.
    func testAccountsStay() throws {
        let r = FileManager.default.temporaryDirectory.appendingPathComponent("root-" + UUID().uuidString), fm = FileManager.default
        try fm.createDirectory(at: r.appendingPathComponent("etc"), withIntermediateDirectories: true)
        try fm.createDirectory(at: r.appendingPathComponent("var/lib/dbus"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: r) }
        func write(_ p: String, _ t: String) throws { try t.write(to: r.appendingPathComponent(p), atomically: true, encoding: .utf8) }
        func read(_ p: String) throws -> String { try String(contentsOf: r.appendingPathComponent(p), encoding: .utf8) }
        try write("etc/passwd", "root:x:0:0:root:/root:/bin/bash\nada:x:1000:1000::/home/ada:/bin/bash\n")
        try write("etc/shadow", "root:mine:1::::::\nada:secret:1::::::\n")
        try LinuxAppStore.keepAccounts(r)
        try write("etc/passwd", "root:x:0:0:root:/root:/bin/sh\nmessagebus:x:100:101::/nonexistent:/usr/sbin/nologin\n")
        try write("etc/shadow", "root:*:1::::::\nmessagebus:!:1::::::\n")
        try write("etc/machine-id", "0123456789abcdef0123456789abcdef\n")
        try LinuxAppStore.accountsBack(r)
        XCTAssertEqual(try read("etc/passwd"), "root:x:0:0:root:/root:/bin/bash\nada:x:1000:1000::/home/ada:/bin/bash\nmessagebus:x:100:101::/nonexistent:/usr/sbin/nologin\n")
        XCTAssertEqual(try read("etc/shadow"), "root:mine:1::::::\nada:secret:1::::::\nmessagebus:!:1::::::\n")
        let id = try read("etc/machine-id")
        XCTAssertNotEqual(id, "0123456789abcdef0123456789abcdef\n")
        XCTAssertEqual(id.count, 33)
        XCTAssertFalse(fm.fileExists(atPath: r.appendingPathComponent("var/lib/pocketdistro/accounts").path))
    }

    /// A program that prints without end: the memory stays, and Ctrl-C is heard.
    func testEndlessOutput() async throws {
        try await waitUntil("a shell") { Store.shared?.current?.handle != nil }
        let s = try XCTUnwrap(Store.shared?.current)
        s.sendKeys(Array("printf 'BEFORE-%s\\n' yes\r".utf8))
        try await waitUntil("the prompt") { s.tail(8192).contains("BEFORE-yes") }
        s.sendKeys(Array("cat /dev/zero | tr '\\0' 'y'\r".utf8))
        var most = 0
        for _ in 0..<50 { try await Task.sleep(nanoseconds: 100_000_000); most = max(most, s.waiting) }
        print("ENDLESS most waiting: \(most)")
        XCTAssertLessThan(most, 3 << 20)
        s.sendKeys([3])
        s.sendKeys(Array("printf 'AFTER-%s\\n' yes\r".utf8))
        try await waitUntil("Ctrl-C") { s.tail(8192).contains("AFTER-yes") }
    }
}
