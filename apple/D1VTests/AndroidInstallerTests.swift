#if os(macOS)
import CryptoKit
import XCTest
@testable import D1V

@MainActor
final class AndroidInstallerTests: XCTestCase {
    private var folder: URL!
    private var root: URL { folder.appendingPathComponent("sdk") }
    private var devices: URL { folder.appendingPathComponent("avd") }
    private var downloads: URL { root.appendingPathComponent(".d1v-downloads") }
    private let base = URL(string: "https://sdk.test/repo/")!
    private var zips: [String: Data] = [:]
    private var abi: String { AndroidSDK.abi }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("android-install-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        AndroidStub.reset()
        zips = [
            "tools.zip": try zip("platform-tools", file: "adb"),
            "emulator.zip": try zip("emulator", file: "emulator"),
            "image.zip": try zip(abi, file: "system.img"),
        ]
        serve()
    }

    override func tearDown() async throws {
        AndroidStub.reset()
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Catalog

    func testCatalogPicksStableNewestForThisMac() throws {
        let arch = AndroidCatalog.hostArch
        let other = arch == "x64" ? "aarch64" : "x64"
        let tools = try XCTUnwrap(AndroidCatalog(Data(catalogXML([
            package("emulator", revision: 9, channel: 2, url: "preview.zip"),
            package("emulator", revision: 8, obsolete: true, url: "old.zip"),
            package("emulator", revision: 5, url: "five.zip"),
            package("emulator", revision: 6, archives: [
                archive("linux.zip", os: "linux", arch: arch), archive("other.zip", os: "macosx", arch: other),
                archive("six.zip", os: "macosx", arch: arch)]),
        ]).utf8), base: base.appendingPathComponent("repository.xml")))
        let emulator = try XCTUnwrap(tools.tool(.emulator, path: "emulator"))
        XCTAssertEqual(emulator.url.absoluteString, "https://sdk.test/repo/six.zip")
        XCTAssertEqual(emulator.revision, "6.1.2")
        XCTAssertEqual(emulator.license, "test-license")

        let images = ["android-35;google_apis", "android-36;google_apis", "android-36.1;google_apis",
                      "android-37.0;google_apis", "android-36-ext19;google_apis", "android-99;google_apis_playstore",
                      "android-Baklava;google_apis"].map { package("system-images;\($0);\(abi)", url: "\($0).zip") }
        let catalog = try XCTUnwrap(AndroidCatalog(Data(catalogXML(images + [
            package("system-images;android-40;google_apis;mips", url: "mips.zip"),
            package("system-images;android-41;google_apis;\(abi)", channel: 3, url: "canary.zip"),
        ]).utf8), base: base.appendingPathComponent("sys.xml")))
        XCTAssertEqual(catalog.newestImage()?.path, "system-images;android-36;google_apis;\(abi)")
    }

    func testPlanHoldsOnlyWhatIsMissing() async throws {
        try executable(root.appendingPathComponent("platform-tools/adb"))
        let installer = installer()
        let plan = try await prepared(installer)
        XCTAssertEqual(plan.packages.map(\.component), [.emulator, .systemImage])
        XCTAssertEqual(plan.licenses.map(\.id), ["test-license"])
        XCTAssertTrue(plan.createsDevice)
        XCTAssertEqual(plan.downloadSize, Int64(zips["emulator.zip"]!.count + zips["image.zip"]!.count))
        XCTAssertGreaterThan(plan.requiredSpace, 9_000_000_000)
        XCTAssertFalse(AndroidStub.requests.contains { $0.url!.pathExtension == "zip" })
    }

    func testForeignAddressIsRefused() async throws {
        AndroidStub.serve("repository.xml", Data(catalogXML([
            package("platform-tools", url: "https://elsewhere.test/tools.zip"),
            package("emulator", url: "emulator.zip"),
        ]).utf8))
        let installer = installer()
        installer.prepare()
        await installer.task?.value
        XCTAssertEqual(installer.phase, .failed(.catalog))
    }

    func testOffline() async {
        AndroidStub.reset()
        let installer = installer()
        installer.prepare()
        await installer.task?.value
        XCTAssertEqual(installer.phase, .failed(.offline))
    }

    // MARK: Install

    func testFullInstall() async throws {
        let installer = installer()
        try await install(installer)
        XCTAssertEqual(installer.phase, .done)
        let sdk = AndroidSDK(root: root, devicesFolder: devices)
        XCTAssertEqual(sdk.missing, [])
        XCTAssertEqual(sdk.devices, ["D1V_Phone"])
        let config = try XCTUnwrap(AndroidSDK.settings(devices.appendingPathComponent("D1V_Phone.avd/config.ini")))
        XCTAssertEqual(config["image.sysdir.1"], "system-images/android-36/google_apis/\(abi)/")
        XCTAssertEqual(config["target"], "android-36")
        XCTAssertEqual(config["tag.id"], "google_apis")
        XCTAssertEqual(config["abi.type"], abi)
        XCTAssertEqual(config["hw.keyboard"], "yes")
        XCTAssertEqual(config["hw.ramSize"], "2048")
        XCTAssertEqual(config["disk.dataPartition.size"], "6G")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: downloads.path), [])
        let license = try String(contentsOf: root.appendingPathComponent("licenses/test-license"), encoding: .utf8)
        XCTAssertEqual(license, "\n" + sha1(Data("Terms of use\n\nFirst line second line".utf8)))

        installer.prepare()
        await installer.task?.value
        XCTAssertEqual(installer.phase, .done)
    }

    func testResumesAPartialDownload() async throws {
        let data = zips["tools.zip"]!
        try write(data.prefix(1000), to: downloads.appendingPathComponent("tools.zip.part"))
        let installer = installer()
        try await install(installer)
        XCTAssertEqual(installer.phase, .done)
        let request = AndroidStub.requests.first { $0.url!.lastPathComponent == "tools.zip" }
        XCTAssertEqual(request?.value(forHTTPHeaderField: "Range"), "bytes=1000-")
    }

    func testServerThatIgnoresRangeRestarts() async throws {
        AndroidStub.ignoresRange = true
        try write(Data(repeating: 7, count: 1000), to: downloads.appendingPathComponent("tools.zip.part"))
        let installer = installer()
        try await install(installer)
        XCTAssertEqual(installer.phase, .done)
    }

    func testWrongChecksumKeepsFinishedParts() async throws {
        var bad = zips["emulator.zip"]!
        bad[bad.count / 2] ^= 0xff
        AndroidStub.serve("emulator.zip", bad)
        let installer = installer()
        try await install(installer)
        XCTAssertEqual(installer.phase, .failed(.checksum(.emulator)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: downloads.appendingPathComponent("emulator.zip.part").path))
        let plan = try await prepared(installer)
        XCTAssertEqual(plan.packages.map(\.component), [.emulator, .systemImage])
    }

    func testNotEnoughSpace() async throws {
        let installer = installer(space: 1_000)
        let plan = try await prepared(installer)
        installer.install()
        await installer.task?.value
        XCTAssertEqual(installer.phase, .failed(.space(needed: plan.requiredSpace, available: 1_000)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }

    func testIncompleteDestinationIsMovedAside() async throws {
        try write(Data("keep".utf8), to: root.appendingPathComponent("emulator/notes"))
        let installer = installer()
        try await install(installer)
        XCTAssertEqual(installer.phase, .done)
        let aside = try XCTUnwrap(try FileManager.default.contentsOfDirectory(atPath: downloads.path)
            .first { $0.hasPrefix("replaced-emulator-") })
        XCTAssertEqual(try Data(contentsOf: downloads.appendingPathComponent(aside + "/notes")), Data("keep".utf8))
    }

    func testCancelKeepsThePartAndResumes() async throws {
        let data = zips["tools.zip"]!
        AndroidStub.stall = "tools.zip"
        let installer = installer()
        _ = try await prepared(installer)
        installer.install()
        let part = downloads.appendingPathComponent("tools.zip.part")
        for _ in 0..<500 where AndroidInstallWork.fileSize(part) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        installer.cancel()
        XCTAssertEqual(installer.phase, .idle)
        await installer.task?.value
        XCTAssertEqual(installer.phase, .idle)
        XCTAssertEqual(AndroidInstallWork.fileSize(part), Int64(data.count / 2))

        AndroidStub.stall = nil
        try await install(installer)
        XCTAssertEqual(installer.phase, .done)
    }

    // MARK: Licenses and devices

    func testLicenseHashReflowsLikeSdkmanager() {
        XCTAssertEqual(AndroidInstallWork.licenseHash("\n  Title\n\nOne   line\nand the next.\n\n"),
                       sha1(Data("Title\n\nOne line and the next.".utf8)))
    }

    func testAcceptanceIsAppended() async throws {
        let file = root.appendingPathComponent("licenses/test-license")
        try write(Data("\nolder".utf8), to: file)
        try await install(installer())
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines.first, "older")
    }

    func testAnExistingDeviceIsNotOverwritten() throws {
        try write(Data("x".utf8), to: root.appendingPathComponent("system-images/android-36/google_apis/\(abi)/system.img"))
        try write(Data("mine".utf8), to: devices.appendingPathComponent("D1V_Phone.ini"))
        try AndroidInstallWork.createDevice(AndroidSDK(root: root, devicesFolder: devices))
        XCTAssertEqual(try Data(contentsOf: devices.appendingPathComponent("D1V_Phone.ini")), Data("mine".utf8))
        XCTAssertEqual(AndroidSDK(root: root, devicesFolder: devices).devices, ["D1V_Phone_2"])
    }

    // MARK: Helpers

    private func installer(space: Int64 = .max) -> AndroidInstaller {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AndroidStub.self]
        return AndroidInstaller(root: root, devicesFolder: devices,
                                repositoryCatalog: base.appendingPathComponent("repository.xml"),
                                imageCatalog: base.appendingPathComponent("sys.xml"),
                                configuration: configuration, availableSpace: { _ in space })
    }

    private func prepared(_ installer: AndroidInstaller) async throws -> AndroidInstallPlan {
        installer.prepare()
        await installer.task?.value
        guard case .ready(let plan) = installer.phase else {
            XCTFail("not ready: \(installer.phase)")
            throw CancellationError()
        }
        return plan
    }

    private func install(_ installer: AndroidInstaller) async throws {
        _ = try await prepared(installer)
        installer.install()
        await installer.task?.value
    }

    private func serve() {
        AndroidStub.serve("repository.xml", Data(catalogXML([
            package("platform-tools", url: "tools.zip", data: zips["tools.zip"]!),
            package("emulator", url: "emulator.zip", data: zips["emulator.zip"]!),
        ]).utf8))
        AndroidStub.serve("sys.xml", Data(catalogXML([
            package("system-images;android-36;google_apis;\(abi)", url: "image.zip", data: zips["image.zip"]!),
        ]).utf8))
        for (name, data) in zips { AndroidStub.serve(name, data) }
    }

    private func catalogXML(_ packages: [String]) -> String {
        """
        <sdk:repository xmlns:sdk="urn:test">
        <license id="test-license" type="text">Terms of use

        First line
        second line</license>
        \(packages.joined(separator: "\n"))
        </sdk:repository>
        """
    }

    private func package(_ path: String, revision: Int = 1, channel: Int = 0, obsolete: Bool = false,
                         url: String = "", data: Data = Data([0]), archives: [String]? = nil) -> String {
        """
        <remotePackage path="\(path)"\(obsolete ? " obsolete=\"true\"" : "")>
        <revision><major>\(revision)</major><minor>1</minor><micro>2</micro></revision>
        <display-name>\(path)</display-name><uses-license ref="test-license"/>
        <dependencies><dependency path="emulator"><min-revision><major>99</major></min-revision></dependency></dependencies>
        <channelRef ref="channel-\(channel)"/>
        <archives>\((archives ?? [archive(url, data: data)]).joined())</archives>
        </remotePackage>
        """
    }

    private func archive(_ url: String, data: Data = Data([0]), os: String? = nil, arch: String? = nil) -> String {
        "<archive><complete><size>\(data.count)</size><checksum type=\"sha1\">\(sha1(data))</checksum><url>\(url)</url></complete>"
            + (os.map { "<host-os>\($0)</host-os>" } ?? "") + (arch.map { "<host-arch>\($0)</host-arch>" } ?? "") + "</archive>"
    }

    private func sha1(_ data: Data) -> String {
        Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func write(_ data: Data, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }

    private func executable(_ file: URL) throws {
        try write(Data((0..<8192).map { _ in UInt8.random(in: 0...255) }), to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }

    /// A zip with `top/file` in it, as Google's are laid out.
    private func zip(_ top: String, file: String) throws -> Data {
        let source = folder.appendingPathComponent("source/" + top)
        try executable(source.appendingPathComponent(file))
        let archive = folder.appendingPathComponent(top + ".zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--keepParent", source.path, archive.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return try Data(contentsOf: archive)
    }
}

/// Answers for `sdk.test`; anything not served is as good as no network.
private final class AndroidStub: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var files: [String: Data] = [:]
    nonisolated(unsafe) private static var seen: [URLRequest] = []
    nonisolated(unsafe) static var ignoresRange = false
    /// This file stops half way and never ends.
    nonisolated(unsafe) static var stall: String?

    static var requests: [URLRequest] { lock.withLock { seen } }
    static func serve(_ name: String, _ data: Data) { lock.withLock { files[name] = data } }
    static func reset() {
        lock.withLock { (files, seen) = ([:], []) }
        ignoresRange = false
        stall = nil
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let found = Self.lock.withLock { () -> Data? in
            Self.seen.append(request)
            return Self.files[url.lastPathComponent]
        }
        guard var data = found else { return client!.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
        var status = 200
        var headers = ["Content-Type": "application/octet-stream"]
        if !Self.ignoresRange, let range = request.value(forHTTPHeaderField: "Range"),
           let start = Int(range.dropFirst(6).dropLast()), start < data.count {
            headers["Content-Range"] = "bytes \(start)-\(data.count - 1)/\(data.count)"
            data = Data(data.dropFirst(start))
            status = 206
        }
        client!.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                                             headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        if Self.stall == url.lastPathComponent { return client!.urlProtocol(self, didLoad: Data(data.prefix(data.count / 2))) }
        client!.urlProtocol(self, didLoad: data)
        client!.urlProtocolDidFinishLoading(self)
    }
}
#endif
