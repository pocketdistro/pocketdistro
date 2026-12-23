import XCTest
@testable import LxTerm

/// Terminals over a long launch: each closed tab gives its place back (there were 32 for as long
/// as the app ran, then no shell started any more).
@MainActor
final class SessionTests: XCTestCase {
    func testManyShellsOneAfterTheOther() async throws {
        let end = Date().addingTimeInterval(60)
        while Store.shared?.current?.handle == nil, Date() < end { try await Task.sleep(nanoseconds: 200_000_000) }
        let first = try XCTUnwrap(Store.shared?.current)
        for i in 1...90 {
            let s = Session(accelerated: false, distro: .debian)
            s.start()
            XCTAssertNotNil(s.handle, "shell \(i)")
            s.close()
            if s.handle != nil || i % 15 == 0 { try await Task.sleep(nanoseconds: 2_000_000_000) }
        }
        first.sendKeys(Array("printf 'STILL-%s\\n' here\r".utf8))
        let late = Date().addingTimeInterval(60)
        while !first.tail(8192).contains("STILL-here"), Date() < late { try await Task.sleep(nanoseconds: 200_000_000) }
        XCTAssertTrue(first.tail(8192).contains("STILL-here"))
    }
}
