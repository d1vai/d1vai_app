#if os(macOS)
import XCTest
@testable import D1V

/// The settled part of streaming text renders the same on its own: parsing it and the rest
/// separately gives the blocks of parsing the whole.
final class LiveMarkdownSplitterTests: XCTestCase {
    private func assertSplitMatches(_ document: String, chunk: Int, file: StaticString = #filePath, line: UInt = #line) {
        var stream = LocalLiveStream(key: .init(turnId: "t", agentPath: ["main"], channel: .text), text: "")
        var rest = Substring(document)
        var moved = false
        var step = 0
        while !rest.isEmpty {
            stream.append(String(rest.prefix(chunk)))
            rest = rest.dropFirst(chunk)
            step += 1
            // Every few appends, and always at the end: the whole text is parsed each time.
            guard stream.settledLength > 0, step % 9 == 0 || rest.isEmpty else { continue }
            moved = true
            let split = MarkdownDocument.parse(String(stream.settledText)) + MarkdownDocument.parse(String(stream.unsettledText))
            XCTAssertEqual(split, MarkdownDocument.parse(stream.text), "cut at \(stream.settledLength)", file: file, line: line)
        }
        XCTAssertTrue(moved, "never settled", file: file, line: line)
    }

    private let blocks = [
        "## Heading\n\nA paragraph with `code` and **bold** text that runs on for a while.",
        "1. first item\n2. second item\n\n3. third item after a blank line\n   continued under it",
        "- bullet\n\n  indented paragraph in the bullet\n- another",
        "```swift\nlet a = 1\n\n\nlet b = 2\n```",
        "> quoted line\n> more quote\n\n> another quote",
        "| a | b |\n| --- | --- |\n| 1 | 2 |",
        "Lazy list:\n* one\nlazy continuation\n\nAfter the list.",
        "~~~\nfence with tildes\n\n~~~~",
        "---",
        "```\nunterminated at the end of a block but closed later\n\n```",
    ]

    func testCutsKeepTheBlocksOfTheWholeText() {
        var document = ""
        for round in 0..<30 {
            document += blocks[round % blocks.count] + "\n\n" + String(repeating: "Filler sentence number \(round). ", count: 12) + "\n\n"
        }
        for chunk in [3, 20, 131] {
            assertSplitMatches(document, chunk: chunk)
        }
    }

    func testAnOpenFenceIsNeverCut() {
        var stream = LocalLiveStream(key: .init(turnId: "t", agentPath: ["main"], channel: .text), text: "")
        let intro = "Intro paragraph.\n\n"
        stream.append(intro + "```\n")
        for index in 0..<400 { stream.append("line \(index)\n\nmore\n") }
        // At most before the fence: never inside it.
        XCTAssertEqual(stream.settledLength, intro.utf8.count)
        XCTAssertEqual(stream.text, intro + "```\n" + (0..<400).map { "line \($0)\n\nmore\n" }.joined())
    }

    func testCarriageReturnsAndTabsTurnCuttingOff() {
        var stream = LocalLiveStream(key: .init(turnId: "t", agentPath: ["main"], channel: .text), text: "")
        stream.append("a\r\n\r\n")
        for index in 0..<400 { stream.append("Paragraph \(index) with enough words.\n\n") }
        XCTAssertEqual(stream.settledLength, 0)
    }
}
#endif
