import Darwin
import XCTest
@testable import LxTerm

@MainActor
final class DiscoveryTests: XCTestCase {
    private func waitFor(_ condition: () -> Bool, seconds: Int = 10) async throws {
        let end = ContinuousClock.now + .seconds(seconds)
        while !condition() {
            if ContinuousClock.now >= end { throw NSError(domain: "Timed out waiting for test condition", code: 1) }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    /// Claude Code's own port is no server to open; one it starts is.
    func testOwnPortsAreNotShown() {
        for (program, port, inner) in [("claude", 55856, true), ("2.1.358", 55856, true), ("python3", 8000, false), ("python3.13", 55856, false),
                                       ("node", 5173, false), ("", 8080, false), ("codex", 1455, true)] {
            XCTAssertEqual(Ports.inner(.init(port: port, program: program)), inner, "\(program) \(port)")
        }
    }

    func testListeningSocketIsUniqueAndDisappearsOnReuse() async throws {
        let ports = Ports()
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return XCTFail("socket") }
        defer { Darwin.close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)
        var length = socklen_t(address.sin_len)
        let bound = withUnsafeMutablePointer(to: &address) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        guard bound else { return XCTFail("bind") }
        let port = Int(UInt16(bigEndian: address.sin_port))
        await ports.scan(fresh: false)
        XCTAssertFalse(ports.list.contains { $0.port == port })
        XCTAssertEqual(listen(fd, 1), 0)
        let copy = dup(fd)
        guard copy >= 0 else { return XCTFail("dup") }
        await ports.scan(fresh: true)
        XCTAssertEqual(ports.list.filter { $0.port == port }.count, 1)
        Darwin.close(copy)
        let file = Darwin.open("/dev/null", O_RDONLY)
        guard file >= 0 else { return XCTFail("open") }
        defer { Darwin.close(file) }
        XCTAssertEqual(dup2(file, fd), fd)
        await ports.scan(fresh: true)
        XCTAssertFalse(ports.list.contains { $0.port == port })
    }

    func testSizeIsLazyCachedAndInvalidatedAfterRemoval() async throws {
        let fm = FileManager.default
        let d = Distro(id: UUID().uuidString, name: "Test", detail: "", repo: "test", tag: "", megabytes: 0)
        try fm.createDirectory(at: d.root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: d.root) }
        let marker = d.root.appendingPathComponent(".lxterm-ok")
        let file = d.root.appendingPathComponent("data")
        try Data().write(to: marker)
        try Data(repeating: 1, count: 65536).write(to: file)
        let m = DistroManager(catalog: [.debian, d])
        m.refresh()
        XCTAssertTrue(m.installed.contains(d))
        XCTAssertTrue(m.sizes.isEmpty)
        m.showSizes()
        defer { m.hideSizes() }
        try await waitFor { m.sizes[d.id] != nil }
        let first = try XCTUnwrap(m.sizes[d.id])
        XCTAssertGreaterThan(first, 0)
        XCTAssertNil(m.sizes["debian"])
        try Data(repeating: 2, count: 512 * 1024).write(to: file)
        m.refresh()
        XCTAssertEqual(m.sizes[d.id], first)
        try fm.removeItem(at: marker)
        m.refresh()
        XCTAssertNil(m.sizes[d.id])
        try Data().write(to: marker)
        m.refresh()
        try await waitFor { (m.sizes[d.id] ?? 0) > first }
    }
}
