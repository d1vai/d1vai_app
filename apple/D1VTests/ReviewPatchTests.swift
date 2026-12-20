#if os(macOS)
import XCTest
@testable import D1V

final class ReviewPatchTests: XCTestCase {
    let diff = "--- a/file.swift\n+++ b/file.swift\n@@ -1,2 +1,3 @@\n let a = 1\n-old\n+new\n+extra\n"
    func testUndoOnDiskProtectsLaterChanges() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("file.swift")
        let change = LocalFileChange(callId: "a", path: "file.swift", diff: diff, seq: 1)
        let original = Data("let a = 1\nnew\nextra\nuntouched\n".utf8)
        try original.write(to: file)
        try ReviewPatch.undo(change, cwd: root.path)
        XCTAssertEqual(try Data(contentsOf: file), Data("let a = 1\nold\nuntouched\n".utf8))
        XCTAssertThrowsError(try ReviewPatch.undo(change, cwd: root.path))
        try FileManager.default.removeItem(at: file)
        let target = root.appendingPathComponent("target")
        try original.write(to: target)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        XCTAssertThrowsError(try ReviewPatch.undo(change, cwd: root.path))
        XCTAssertEqual(try Data(contentsOf: target), original)
    }

    func testConflictsAndMultipleFiles() {
        XCTAssertThrowsError(try ReviewPatch(diff).reverse(Data("let a = 1\nchanged\nextra\n".utf8)))
        XCTAssertFalse(ReviewPatch(diff + diff).valid)
        XCTAssertFalse(ReviewPatch(String(diff.dropLast(8))).valid)
    }

    func testNoFinalNewlineAndMultipleHunks() throws {
        let patch = ReviewPatch("--- a/a\n+++ b/a\n@@ -1 +1 @@\n-A\n+B\n@@ -3 +3 @@\n-C\n\\ No newline at end of file\n+D\n\\ No newline at end of file\n")
        XCTAssertEqual(try patch.reverse(Data("B\n2\nD".utf8)), Data("A\n2\nC".utf8))
    }

    func testInspectorSizing() {
        XCTAssertEqual(InspectorSizing.width(available: 1028, requested: 0), 535)
        XCTAssertEqual(InspectorSizing.width(available: 1600, requested: 0), 600)
        XCTAssertEqual(InspectorSizing.width(available: 800, requested: 590), 440)
        XCTAssertEqual(InspectorSizing.width(available: 1200, requested: 590), 590)
    }

    func testSelectionAndHighlighting() {
        let doc = ReviewDocument(source: diff, path: "file.swift", diff: true)
        XCTAssertEqual(doc.location((doc.text as NSString).range(of: "new\nextra")), "+2–3")
        XCTAssertFalse(doc.colors.isEmpty)
        let code = ReviewDocument(source: "😀\nlet b = 2\n", path: "file.swift", diff: false)
        XCTAssertEqual(code.location(NSRange(location: 3, length: 9)), "2")
    }
}
#endif
