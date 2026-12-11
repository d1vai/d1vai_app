#if os(macOS)
import XCTest
@testable import D1V

/// `TaskOutputBuffer` keeps its lines and character count as reads arrive; this checks it
/// against splitting and trimming the whole text after every read.
final class TaskOutputBufferIncrementalTests: XCTestCase {
    private struct Reference {
        var text = ""
        var nextOffset: UInt64?

        mutating func append(_ result: LocalTasksTailResult) {
            if let nextOffset, result.nextOffset < nextOffset { text = "" }
            text += result.text
            if text.count > TaskOutputBuffer.limit {
                text = String(text.suffix(TaskOutputBuffer.limit))
                if let newline = text.firstIndex(of: "\n") { text = String(text[text.index(after: newline)...]) }
            }
            nextOffset = result.nextOffset
        }

        var lines: [String] {
            let all = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            return all.last == "" ? Array(all.dropLast()) : all
        }
    }

    func testMatchesSplittingTheWholeText() {
        var generator = SystemRandomNumberGenerator()
        var buffer = TaskOutputBuffer()
        var reference = Reference()
        var offset: UInt64 = 0
        let pieces = ["build ok\n", "\n", "partial ", "line\r", "\nnext\n", "e\u{301}", "\u{301}x\n", "", String(repeating: "y", count: 9_000) + "\n"]
        for step in 0..<400 {
            var chunk = ""
            for _ in 0..<Int.random(in: 1...30, using: &generator) { chunk += pieces.randomElement(using: &generator)! }
            if step % 97 == 96 {
                offset = 0 // the log was rewritten
            } else {
                offset += UInt64(chunk.utf8.count)
            }
            let result = LocalTasksTailResult(text: chunk, nextOffset: offset)
            buffer.append(result)
            reference.append(result)
            XCTAssertEqual(buffer.text, reference.text, "step \(step)")
            XCTAssertEqual(buffer.lines(matching: ""), reference.lines, "step \(step)")
            XCTAssertEqual(buffer.nextOffset, reference.nextOffset)
        }
        XCTAssertEqual(buffer.lines(matching: "build"), reference.lines.filter { $0.contains("build") })
    }
}
#endif
