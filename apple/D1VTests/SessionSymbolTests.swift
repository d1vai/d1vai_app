#if os(macOS)
import AppKit
import XCTest
@testable import D1V

/// Session gitmoji drawn as line symbols.
final class SessionSymbolTests: XCTestCase {
    func testEverySymbolExists() {
        let missing = SessionSymbol.table.filter { NSImage(systemSymbolName: $0.value, accessibilityDescription: nil) == nil }
        XCTAssertTrue(missing.isEmpty, "symbols this Mac does not have: \(missing)")
    }

    func testTheDaemonsListAndThePickerAreCovered() throws {
        let unmapped = SessionEmojiPicker.choices.filter { SessionSymbol.name(for: $0) == nil }
        XCTAssertEqual(unmapped, [])
        // The daemon's allow-list, read from its source when the checkout sits next to this one.
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("d1v-cli/d1v-agent/src/title.rs")
        guard let text = try? String(contentsOf: source, encoding: .utf8) else {
            throw XCTSkip("d1v-cli is not checked out next to d1vai_app.")
        }
        let block = try XCTUnwrap(text.range(of: "pub const GITMOJIS").map { String(text[$0.upperBound...]) }?
            .components(separatedBy: "];").first)
        let daemon = block.components(separatedBy: "(\"").dropFirst().compactMap { $0.components(separatedBy: "\"").first }
        XCTAssertEqual(daemon.count, 30)
        XCTAssertEqual(daemon.filter { SessionSymbol.name(for: $0) == nil }, [])
        XCTAssertEqual(Set(daemon), Set(SessionEmojiPicker.choices), "the picker offers the daemon's list")
    }

    func testVariationSelectorsAndUnknownEmoji() {
        XCTAssertEqual(SessionSymbol.name(for: "⚡️"), "bolt")
        XCTAssertEqual(SessionSymbol.name(for: "⚡"), "bolt")
        XCTAssertEqual(SessionSymbol.name(for: " ♻️ "), "arrow.triangle.2.circlepath")
        XCTAssertEqual(SessionSymbol.name(for: "🧑‍💻"), "laptopcomputer")
        XCTAssertNil(SessionSymbol.name(for: "🦄"), "drawn as the emoji itself")
        XCTAssertNil(SessionSymbol.drawable(for: "🦄"))
        XCTAssertEqual(SessionSymbol.drawable(for: "🐛"), "ladybug")
    }
}
#endif
