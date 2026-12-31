import Darwin
import XCTest
@testable import LxTerm

@MainActor
final class TerminalOutputTests: XCTestCase {
    func testTerminalOutputKeepsOrderAcrossFlushes() {
        var queue = TerminalOutput()
        let bytes = [UInt8](0...255)
        var sent = Data(), received = Data()
        for i in 0..<6000 {
            let part = bytes.prefix(i % 256 + 1)
            sent.append(contentsOf: part)
            part.withUnsafeBytes { queue.append(contentsOf: $0) }
            if i == 2800 {
                let batch = queue.take(all: false)
                XCTAssertEqual(batch.count, 1)
                XCTAssertEqual(batch[0].count, 256 * 1024)
                received.append(contentsOf: batch[0])
                XCTAssertEqual(queue.count, sent.count - received.count)
            }
        }
        for part in queue.take(all: true) { received.append(contentsOf: part) }
        XCTAssertEqual(received, sent)
        XCTAssertEqual(queue.count, 0)
        XCTAssertTrue(queue.take(all: false).isEmpty)
    }
}
