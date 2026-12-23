import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import LxTerm

/// Linked folders (/mnt/NAME) and files dropped on the terminal, with a real shell.
@MainActor
final class FolderTests: XCTestCase {
    private struct Late: Error { let what: String }

    private func waitUntil(_ what: String, _ seconds: Double = 60, _ f: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !f() {
            guard Date() < end else { throw Late(what: what) }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private func shell() async throws -> Session {
        try await waitUntil("a shell") { Store.shared?.current?.handle != nil }
        let s = try XCTUnwrap(Store.shared?.current)
        s.sendKeys(Array("cd; printf 'READY-%s\\n' folders\r".utf8))
        try await waitUntil("the prompt") { s.tail(8192).contains("READY-folders") }
        return s
    }

    private func outside() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("My Notes " + UUID().uuidString.prefix(4), isDirectory: true)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        try Data("from outside\n".utf8).write(to: u.appendingPathComponent("a.md"))
        return u
    }

    func testLinkedFolderIsTheRealOne() async throws {
        let s = try await shell(), u = try outside(), links = LinkedFolders.shared, fm = FileManager.default
        let wrong = await links.add(u)
        XCTAssertNil(wrong)
        let f = try XCTUnwrap(links.folders.last), q = LinuxPath.quoted(f.path)
        XCTAssertEqual(LinuxPath.host(f.path + "/a.md").path, u.appendingPathComponent("a.md").path)
        s.sendKeys(Array("cat \(q)/a.md; echo from-linux > \(q)/b.md; mv \(q)/b.md ~/moved.md && cp ~/moved.md \(q)/c.md; ls /mnt; printf 'ONE-%s\\n' done\r".utf8))
        try await waitUntil("the first commands") { s.tail(8192).contains("ONE-done") }
        XCTAssertTrue(s.tail(8192).contains("from outside"))
        XCTAssertEqual(try? String(contentsOf: u.appendingPathComponent("c.md"), encoding: .utf8), "from-linux\n")
        XCTAssertFalse(fm.fileExists(atPath: u.appendingPathComponent("b.md").path))

        links.setReadOnly(f, true)
        try await waitUntil("read only") { LinkedFolders.isReadOnly(LinuxPath.host(f.path)) }
        s.sendKeys(Array("rm -rf \(q); echo no > \(q)/d.md; echo no >> \(q)/a.md; printf 'TWO-%s\\n' done\r".utf8))
        try await waitUntil("the read-only commands") { s.tail(8192).contains("TWO-done") }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: u.path).sorted(), ["a.md", "c.md"])
        XCTAssertEqual(try String(contentsOf: u.appendingPathComponent("a.md"), encoding: .utf8), "from outside\n")

        // unlinking leaves the folder as it is, and what is written to its old place is not in it
        links.remove(f)
        s.sendKeys(Array("ls \(q)/a.md; printf 'THREE-%s\\n' done\r".utf8))
        try await waitUntil("the last command") { s.tail(8192).contains("THREE-done") }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: u.path).count, 2)
        XCTAssertNil(LinkedFolders.url(f.name))
    }

    /// As after a restart of the app: from what is saved.
    func testLinkIsRemembered() async throws {
        let u = try outside(), links = LinkedFolders.shared
        let wrong = await links.add(u)
        XCTAssertNil(wrong)
        let f = try XCTUnwrap(links.folders.last)
        defer { links.remove(f) }
        let saved = try JSONDecoder().decode([LinkedFolders.Folder].self, from: XCTUnwrap(UserDefaults.standard.data(forKey: "linkedFolders")))
        let mine = try XCTUnwrap(saved.first { $0.name == f.name })
        var stale = false
        let back = try URL(resolvingBookmarkData: mine.bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
        XCTAssertEqual(back.resolvingSymlinksInPath().path, u.resolvingSymlinksInPath().path)
    }

    func testDroppedFileLandsInTheShellsFolder() async throws {
        let s = try await shell(), u = try outside()
        let dir = "drop-\(UUID().uuidString.prefix(6))"
        s.sendKeys(Array("mkdir -p '\(dir)/in here' && cd '\(dir)/in here'; printf 'IN-%s\\n' place\r".utf8))
        try await waitUntil("the folder") { s.tail(8192).contains("IN-place") }
        XCTAssertEqual(s.dropFolder().path, "/root/\(dir)/in here")
        for _ in 0..<2 {                                           // (twice: the second one gets a name of its own)
            let p = try XCTUnwrap(NSItemProvider(contentsOf: u.appendingPathComponent("a.md")))
            print("DROP", p.registeredTypeIdentifiers, p.suggestedName ?? "no name", FileDrop.fileType(p) ?? "no file type")
            await withCheckedContinuation { c in s.dropped([p]) { c.resume() } }
        }
        print("DROP tail", s.tail(1500).debugDescription)
        let names = try FileManager.default.contentsOfDirectory(atPath: s.dropFolder().host.path).sorted()
        XCTAssertEqual(names, ["a 2.md", "a.md"])
        s.sendKeys(Array("cat 'a 2.md'; printf 'CAT-%s\\n' done\r".utf8))
        try await waitUntil("cat") { s.tail(8192).contains("CAT-done") }
        XCTAssertTrue(s.tail(8192).contains("from outside"))
        // text is typed, not run
        await withCheckedContinuation { c in s.dropped([NSItemProvider(object: "echo t-\"x\"" as NSString)]) { c.resume() } }
        try await waitUntil("the text") { s.tail(8192).contains("echo t-\"x\"") }
        XCTAssertFalse(s.tail(8192).contains("t-x"))
        s.sendKeys([3])
        s.sendKeys(Array("cd\r".utf8))
    }

    func testEscapedPaths() {
        XCTAssertEqual(FileDrop.escaped("/root/My File (1).png"), "/root/My\\ File\\ \\(1\\).png")
        XCTAssertEqual(FileDrop.escaped("/root/Türkçe.txt"), "/root/Türkçe.txt")
    }
}
