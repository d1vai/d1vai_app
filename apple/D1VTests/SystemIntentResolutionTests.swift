#if os(macOS)
import XCTest
@testable import D1V

/// How intent parameters from Shortcuts, Spotlight and Siri are resolved.
final class SystemIntentResolutionTests: XCTestCase {
    private typealias F = SystemFixture
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("d1v-intent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testFolderMustExistAndBeADirectory() throws {
        XCTAssertEqual(try SystemIntentResolution.folder(folder).path, folder.standardizedFileURL.path)
        XCTAssertEqual(try SystemIntentResolution.folder(path: "  \(folder.path)  ").path, folder.standardizedFileURL.path)
        XCTAssertEqual(try SystemIntentResolution.folder(path: "~").path, NSHomeDirectory())

        let file = folder.appendingPathComponent("a.txt")
        try Data("x".utf8).write(to: file)
        XCTAssertThrowsError(try SystemIntentResolution.folder(file)) {
            XCTAssertEqual($0 as? SystemIntentResolution.Failure, .notAFolder(file.path))
        }
        XCTAssertThrowsError(try SystemIntentResolution.folder(nil)) {
            XCTAssertEqual($0 as? SystemIntentResolution.Failure, .noFolder)
        }
        XCTAssertThrowsError(try SystemIntentResolution.folder(path: "relative/dir"))
        XCTAssertThrowsError(try SystemIntentResolution.folder(path: folder.path + "/missing"))
    }

    func testPrompt() {
        XCTAssertEqual(SystemIntentResolution.prompt("  fix the build \n"), "fix the build")
        XCTAssertNil(SystemIntentResolution.prompt("   "))
        XCTAssertNil(SystemIntentResolution.prompt(nil))
    }

    func testSessionQueries() {
        let sessions = [
            F.session("a", title: "Checkout page", updated: F.now - 10, emoji: "🛒", root: "/Users/me/shop", branch: "feat/checkout"),
            F.session("b", title: "Fix login", updated: F.now, emoji: "🔐", cwd: "/Users/me/auth"),
            F.session("c", title: "Old", state: .archived, updated: F.now + 10),
        ]
        XCTAssertEqual(SystemIntentResolution.sessions(matching: "", in: sessions).map(\.id), ["b", "a"])
        XCTAssertEqual(SystemIntentResolution.sessions(matching: "LOGIN", in: sessions).map(\.id), ["b"])
        XCTAssertEqual(SystemIntentResolution.sessions(matching: "shop", in: sessions).map(\.id), ["a"], "matches the folder")
        XCTAssertEqual(SystemIntentResolution.sessions(matching: "checkout", in: sessions).map(\.id), ["a"])
        XCTAssertEqual(SystemIntentResolution.sessions(matching: "🔐", in: sessions).map(\.id), ["b"])
        XCTAssertTrue(SystemIntentResolution.sessions(matching: "old", in: sessions).isEmpty, "archived sessions are left out")
        XCTAssertEqual(SystemIntentResolution.sessions(withIds: ["b", "zzz", "a"], in: sessions).map(\.id), ["b", "a"])
    }

    func testStoppableTasks() {
        let tasks = [F.task("1", session: "a"), F.task("2", session: "a", state: .succeeded), F.task("3", session: "b"),
                     F.task("4", session: "a", state: .queued)]
        XCTAssertEqual(SystemIntentResolution.stoppableTasks(of: "a", in: tasks).map(\.id), ["1", "4"])
    }
}
#endif
