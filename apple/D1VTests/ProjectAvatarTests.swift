#if os(macOS)
import AppKit
import XCTest
@testable import D1V

final class ProjectAvatarTests: XCTestCase {
    func testDiscovery() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        func write(_ path: String, width: Int) throws {
            let url = dir.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 48,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            try bitmap.representation(using: .png, properties: [:])!.write(to: url)
        }
        try write("node_modules/dependency/app-icon.png", width: 20)
        try write("a/b/c/d/e/icon.png", width: 18)
        try fm.createSymbolicLink(at: dir.appendingPathComponent("icons"), withDestinationURL: dir.appendingPathComponent("node_modules/dependency"))
        XCTAssertNil(ProjectArtwork.find(dir.path))
        try write("logo.png", width: 19)
        try write("public/favicon.png", width: 23)
        try Data("invalid".utf8).write(to: dir.appendingPathComponent("app-icon.png"))
        XCTAssertEqual(ProjectArtwork.find(dir.path)?.width, 23)
        try write("src/Desk/Assets/Square44x44Logo.png", width: 32)
        XCTAssertEqual(ProjectArtwork.find(dir.path)?.width, 32)
        try fm.removeItem(at: dir.appendingPathComponent("src"))
        try write("apple/D1V/Resources/Assets.xcassets/AppIcon.appiconset/mac-64.png", width: 45)
        XCTAssertEqual(ProjectArtwork.find(dir.path)?.width, 45)
        try write("build/icon.png", width: 144)
        XCTAssertEqual(ProjectArtwork.find(dir.path)?.height, 16)
    }

    func testSVGAndInitials() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try #"<svg xmlns="http://www.w3.org/2000/svg" width="64" height="64"><circle cx="32" cy="32" r="22"/></svg>"#
            .write(to: dir.appendingPathComponent("favicon.svg"), atomically: true, encoding: .utf8)
        XCTAssertEqual(ProjectArtwork.find(dir.path)?.width, 48)
        XCTAssertEqual(ProjectArtwork.initial("/path/.demo"), "D")
        XCTAssertEqual(ProjectArtwork.initial("/path/项目"), "项")
        XCTAssertNotEqual(ProjectArtwork.hue("/a/test"), ProjectArtwork.hue("/b/test"))
    }
}
#endif
