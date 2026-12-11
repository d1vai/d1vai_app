#if os(macOS)
import XCTest
@testable import D1V

/// The Files pane's folder listing, filter and previews, on a folder made for the test.
@MainActor
final class FilesBrowserModelTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("files-pane-\(UUID().uuidString)", isDirectory: true)
        let fm = FileManager.default
        for folder in ["src/components", "node_modules/left-pad", ".git/objects", "Docs", ".github"] {
            try fm.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        for (path, text) in [("README.md", "# Hello"), ("b.txt", "b"), ("a10.txt", "x"), ("a2.txt", "x"), (".env.example", "KEY="),
                             (".DS_Store", "x"), ("src/App.swift", "struct App {}"), ("src/components/Button.swift", "struct Button {}"),
                             ("node_modules/left-pad/index.js", "module.exports = 1"), (".git/HEAD", "ref"), ("Docs/app-notes.md", "notes")] {
            try text.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testListingPutsFoldersFirstSortsByNameAndHidesGit() throws {
        let nodes = try FilesBrowserModel.listDirectory(root: root, relativePath: "")
        XCTAssertEqual(nodes.map(\.name), [".github", "Docs", "node_modules", "src", ".env.example", "a2.txt", "a10.txt", "b.txt", "README.md"])
        XCTAssertEqual(nodes.filter(\.isDirectory).count, 4)
        XCTAssertTrue(nodes.first { $0.name == "node_modules" }?.isHeavy == true, "listed, marked heavy")
        XCTAssertFalse(nodes.first { $0.name == "src" }?.isHeavy == true)
        XCTAssertEqual(nodes.first { $0.name == "README.md" }?.size, 7)
        XCTAssertNil(nodes.first { $0.name == "src" }?.size)

        let src = try FilesBrowserModel.listDirectory(root: root, relativePath: "src")
        XCTAssertEqual(src.map(\.relativePath), ["src/components", "src/App.swift"])
        XCTAssertThrowsError(try FilesBrowserModel.listDirectory(root: root, relativePath: "missing"))
    }

    func testFlatteningShowsExpandedFoldersChildren() throws {
        var children: [String: [FileNode]] = [:]
        for folder in ["", "src", "src/components"] {
            children[folder] = try FilesBrowserModel.listDirectory(root: root, relativePath: folder)
        }
        let collapsed = FilesBrowserModel.flatten(children: children, expanded: [])
        XCTAssertEqual(collapsed.count, 9)
        XCTAssertTrue(collapsed.allSatisfy { $0.depth == 0 })
        let open = FilesBrowserModel.flatten(children: children, expanded: ["src", "src/components"])
        let src = try XCTUnwrap(open.firstIndex { $0.node.relativePath == "src" })
        XCTAssertEqual(open[src + 1].node.relativePath, "src/components")
        XCTAssertEqual(open[src + 1].depth, 1)
        XCTAssertEqual(open[src + 2].node.relativePath, "src/components/Button.swift")
        XCTAssertEqual(open[src + 2].depth, 2)
        XCTAssertEqual(open[src + 3].node.relativePath, "src/App.swift")
        // A folder expanded but not yet listed shows nothing under it.
        XCTAssertEqual(FilesBrowserModel.flatten(children: ["": children[""]!], expanded: ["src"]).count, 9)
    }

    func testFilterMatchesNamesOrPathsAndSkipsHeavyFolders() {
        XCTAssertTrue(FilesBrowserModel.matches("src/App.swift", query: "app"))
        XCTAssertFalse(FilesBrowserModel.matches("src/App.swift", query: "src"), "names only")
        XCTAssertTrue(FilesBrowserModel.matches("src/App.swift", query: "src/a"), "a / matches the path")
        XCTAssertTrue(FilesBrowserModel.matches("Docs/café.md", query: "CAFE"))
        XCTAssertTrue(FilesBrowserModel.matches("x", query: "  "))

        let found = FilesBrowserModel.search(root: root, query: "app", limit: 50)
        XCTAssertEqual(found.map(\.relativePath), ["Docs/app-notes.md", "src/App.swift"], "breadth first, sorted")
        XCTAssertTrue(FilesBrowserModel.search(root: root, query: "index", limit: 50).isEmpty, "node_modules is not searched")
        XCTAssertTrue(FilesBrowserModel.search(root: root, query: "HEAD", limit: 50).isEmpty, ".git is not searched")
        XCTAssertEqual(FilesBrowserModel.search(root: root, query: "swift", limit: 1).count, 1)
        XCTAssertEqual(FilesBrowserModel.search(root: root, query: "components", limit: 50).map(\.relativePath), ["src/components"])
    }

    func testPreviews() throws {
        XCTAssertEqual(FilesBrowserModel.loadPreview(root.appendingPathComponent("README.md")), .text("# Hello"))
        let big = root.appendingPathComponent("big.log")
        try Data(repeating: 65, count: 2048).write(to: big)
        XCTAssertEqual(FilesBrowserModel.loadPreview(big, limit: 1024), .tooLarge(2048))
        let binary = root.appendingPathComponent("data.bin")
        try Data([0x01, 0x00, 0x02]).write(to: binary)
        XCTAssertEqual(FilesBrowserModel.loadPreview(binary), .binary(3))
        let png = root.appendingPathComponent("dot.png")
        let pngData = ComposerFixtures.png(width: 4, height: 4)
        try pngData.write(to: png)
        XCTAssertEqual(FilesBrowserModel.loadPreview(png), .image(pngData))
        if case .failed = FilesBrowserModel.loadPreview(root.appendingPathComponent("missing.txt")) {} else {
            XCTFail("a missing file fails")
        }
        XCTAssertNil(FilesBrowserModel.text(from: Data([0xFF, 0xFE, 0xFD])), "not UTF-8")
    }

    func testModelLoadsLazilyFiltersAndSelects() async throws {
        let model = FilesBrowserModel(root: root)
        model.loadRootIfNeeded()
        await eventually { model.isRootLoaded }
        XCTAssertEqual(model.visibleRows.count, 9)
        let src = try XCTUnwrap(model.visibleRows.first { $0.node.name == "src" }?.node)
        model.toggle(src)
        await eventually { model.visibleRows.count == 11 }
        model.toggle(src)
        XCTAssertEqual(model.visibleRows.count, 9, "collapsing keeps the listing, hides it")

        model.query = "button"
        await eventually { model.results != nil && !model.isSearching }
        XCTAssertEqual(model.results?.map(\.relativePath), ["src/components/Button.swift"])
        model.query = ""
        XCTAssertNil(model.results)

        let components = FileNode(url: root.appendingPathComponent("src/components"), relativePath: "src/components",
                                  name: "components", isDirectory: true, size: nil)
        model.query = "comp"
        model.showInTree(components)
        XCTAssertEqual(model.query, "")
        XCTAssertEqual(model.expanded, ["src", "src/components"])
        await eventually { model.visibleRows.contains { $0.node.relativePath == "src/components/Button.swift" } }

        let readme = try XCTUnwrap(model.visibleRows.first { $0.node.name == "README.md" }?.node)
        model.select(readme)
        XCTAssertEqual(model.preview, .loading)
        await eventually { model.preview == .text("# Hello") }
        try "# Changed".write(to: readme.url, atomically: true, encoding: .utf8)
        try "new".write(to: root.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        model.refresh()
        await eventually { model.preview == .text("# Changed") && model.visibleRows.contains { $0.node.name == "new.txt" } }
        model.clearSelection()
        XCTAssertNil(model.selected)
        XCTAssertNil(model.preview)
    }

    func testModelsArePerSessionAndFolder() {
        let a = FilesBrowserModel.model(for: "ses_files_a", cwd: root.path)
        XCTAssertTrue(a === FilesBrowserModel.model(for: "ses_files_a", cwd: root.path))
        XCTAssertFalse(a === FilesBrowserModel.model(for: "ses_files_a", cwd: root.appendingPathComponent("src").path))
        XCTAssertFalse(a === FilesBrowserModel.model(for: "ses_files_b", cwd: root.path))
        FilesBrowserModel.keepOnly([])
    }

    private func eventually(timeout: TimeInterval = 5, _ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return XCTFail("timed out", file: file, line: line) }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}
#endif
