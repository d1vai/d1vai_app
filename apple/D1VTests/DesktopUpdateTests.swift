#if os(macOS) && DIRECT_DISTRIBUTION
import XCTest
import AVKit
@testable import D1V

final class DesktopUpdateTests: XCTestCase {
    @MainActor func testTourVideoLifecycle() throws {
        let url = ReleasePage.directory.appendingPathComponent("sessions.mp4")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("No sessions video in this tour") }
        let view = TourVideo(url: url, autoplay: false).makePlayerView()
        XCTAssertEqual(view.player?.isMuted, true)
        XCTAssertEqual(view.player?.rate, 0)
        TourVideo.dismantleNSView(view, coordinator: ())
        XCTAssertNil(view.player)
    }

    func testOfferAndIntegrity() throws {
        let bytes = Data("abc".utf8)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try bytes.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = DesktopFeed.Asset(arch: "arm64", size: 3,
            sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
            url: URL(string: "https://github.com/d1vai/d1vai_app/releases/download/macos-v2.10.0/D1V-AppleSilicon.dmg")!)
        let feed = DesktopFeed(schema: 1, product: "d1v-macos", version: "2.10.0", installers: [asset])
        XCTAssertNotNil(feed.offer(current: "2.9.0", arch: "arm64"))
        for (repo, accepted) in [("d1v-app", true), ("d1vai_app", true), ("other", false)] {
            let renamed = DesktopFeed(schema: 1, product: "d1v-macos", version: "2.10.0", installers: [DesktopFeed.Asset(
                arch: "arm64", size: 3, sha256: asset.sha256,
                url: URL(string: "https://github.com/d1vai/\(repo)/releases/download/v2.10.0/D1V.dmg")!)])
            XCTAssertEqual(renamed.offer(current: "2.9.0", arch: "arm64") != nil, accepted, repo)
        }
        XCTAssertNil(feed.offer(current: "2.9.0", arch: "x64"))
        XCTAssertNil(feed.offer(current: "2.10.0", arch: "arm64"))
        XCTAssertFalse(DesktopFeed.newer("3.0.0-beta", than: "2.0.0"))
        XCTAssertTrue(try MacInstaller.matches(url, asset))
        try Data("xyz".utf8).write(to: url)
        XCTAssertFalse(try MacInstaller.matches(url, asset))
    }

    private func feed(_ version: String, arch: String = "arm64", mandatory: Bool = false) -> DesktopFeed {
        DesktopFeed(schema: 1, product: "d1v-macos", version: version, installers: [DesktopFeed.Asset(
            arch: arch, size: 3, sha256: String(repeating: "a", count: 64),
            url: URL(string: "https://github.com/d1vai/d1vai_app/releases/download/v\(version)/D1V.dmg")!)], forceUpdate: mandatory)
    }

    func testFindsANewerVersionAndNeverCallsAMissingInstallerUpToDate() throws {
        XCTAssertEqual(try MacInstaller.found(in: feed("2.1.0", mandatory: true), current: "2.0.6", arch: "arm64")?.mandatory, true)
        XCTAssertNil(try MacInstaller.found(in: feed("2.0.6"), current: "2.0.6", arch: "arm64"))
        XCTAssertThrowsError(try MacInstaller.found(in: feed("2.1.0"), current: "2.0.6", arch: "x64"))
    }

    @MainActor func testAManualCheckSaysHowItWentAndABackgroundOneStaysQuiet() async throws {
        let updates = UpdateCenter()
        await updates.check(asked: true, find: { nil })
        XCTAssertEqual(updates.state, .upToDate)
        await updates.check(asked: true, find: { throw URLError(.notConnectedToInternet) })
        XCTAssertEqual(updates.state, .failed)
        await updates.check(find: { throw URLError(.notConnectedToInternet) })
        XCTAssertEqual(updates.state, .idle)

        let found = try XCTUnwrap(MacInstaller.found(in: feed("9.0.0", mandatory: true), current: "2.0.6", arch: "arm64"))
        await updates.check(asked: true, find: { found }, download: { found in
            let state = await updates.state
            XCTAssertEqual(state, .downloading("9.0.0"))
            return MacInstaller.Staged(version: found.version, bundle: URL(fileURLWithPath: "/nonexistent"), mandatory: found.mandatory)
        })
        XCTAssertEqual(updates.ready?.version, "9.0.0")
        XCTAssertTrue(updates.required)
        XCTAssertEqual(updates.state, .idle)
    }

    func testSignedBundleInDiskImage() throws {
        guard let path = ProcessInfo.processInfo.environment["D1V_TEST_DMG"] else {
            throw XCTSkip("Requires a disk image with a notarized D1V build")
        }
        let file = URL(fileURLWithPath: path)
        let target = file.deletingLastPathComponent().appendingPathComponent("fixture/D1V.app")
        let staged = try MacInstaller.stage(file, version: MacInstaller.version, target: target)
        defer { try? FileManager.default.removeItem(at: staged.bundle.deletingLastPathComponent()) }
        try MacInstaller.swap(staged.bundle, target)
        try MacInstaller.validate(target, version: MacInstaller.version)
        XCTAssertThrowsError(try MacInstaller.validate(target, version: "0.0.0"))
        try MacInstaller.swap(staged.bundle, target)
    }

    func testSwapAndRollbackInTemporaryDirectory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let old = dir.appendingPathComponent("old"), new = dir.appendingPathComponent("new")
        try Data([1]).write(to: old)
        try Data([2]).write(to: new)
        try MacInstaller.swap(old, new)
        XCTAssertEqual(try Data(contentsOf: old), Data([2]))
        try MacInstaller.swap(old, new)
        XCTAssertEqual(try Data(contentsOf: old), Data([1]))
        XCTAssertFalse(ReleasePage.all.isEmpty)
    }
}
#endif
