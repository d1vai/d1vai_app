#if os(macOS)
import CryptoKit
import Foundation
import Observation

struct AndroidPackage: Equatable, Sendable {
    let component: AndroidComponent
    /// The SDK's name for it, `;` separated; also where it goes below the SDK root.
    let path: String
    let name: String
    let url: URL
    let size: Int64
    let sha1: String
    let license: String
    let revision: String
}

struct AndroidLicense: Equatable, Sendable, Identifiable {
    let id: String
    let text: String
}

struct AndroidInstallPlan: Equatable, Sendable {
    let root: URL
    let packages: [AndroidPackage]
    let licenses: [AndroidLicense]
    let createsDevice: Bool
    var downloadSize: Int64 { packages.reduce(0) { $0 + $1.size } }
    /// Archives and what they unpack to, which together are on disk at the worst moment.
    var requiredSpace: Int64 {
        packages.reduce(createsDevice ? 2_000_000_000 : 0) { total, package in
            switch package.component {
            case .platformTools: total + package.size + 100_000_000
            case .emulator: total + package.size + 1_500_000_000
            case .systemImage: total + package.size + 6_000_000_000
            case .device: total + package.size
            }
        }
    }
}

enum AndroidInstallError: Error, Equatable {
    case offline, catalog
    case space(needed: Int64, available: Int64)
    case checksum(AndroidComponent)
    case unpack(AndroidComponent)
    case writing
}

/// Installs what the Mac lacks to show an Android device, straight from Google's catalogs, so that
/// neither Java nor sdkmanager is needed.
@MainActor @Observable
final class AndroidInstaller {
    static let shared = AndroidInstaller()

    enum Phase: Equatable {
        case idle, preparing
        case ready(AndroidInstallPlan)
        /// `received` and `total` are over the whole plan.
        case downloading(AndroidComponent, received: Int64, total: Int64)
        case unpacking(AndroidComponent)
        case creatingDevice
        case failed(AndroidInstallError)
        case done
    }

    private(set) var phase = Phase.idle
    /// The last run, also after it was cancelled: the next one waits for it to let go of the files.
    private(set) var task: Task<Void, Never>?
    private var generation = 0

    private let fixedRoot: URL?
    private let devicesFolder: URL
    private let repositoryCatalog: URL
    private let imageCatalog: URL
    private let configuration: URLSessionConfiguration
    private let availableSpace: @Sendable (URL) -> Int64?

    init(root: URL? = nil,
         devicesFolder: URL = AndroidSDK.defaultDevicesFolder,
         repositoryCatalog: URL = URL(string: "https://dl.google.com/android/repository/repository2-3.xml")!,
         imageCatalog: URL = URL(string: "https://dl.google.com/android/repository/sys-img/google_apis/sys-img2-3.xml")!,
         configuration: URLSessionConfiguration = .default,
         availableSpace: @escaping @Sendable (URL) -> Int64? = { AndroidInstallWork.availableSpace($0) }) {
        fixedRoot = root
        self.devicesFolder = devicesFolder
        self.repositoryCatalog = repositoryCatalog
        self.imageCatalog = imageCatalog
        self.configuration = configuration
        self.availableSpace = availableSpace
    }

    func prepare() {
        switch phase {
        case .preparing, .downloading, .unpacking, .creatingDevice: return
        default: break
        }
        let sdk = fixedRoot.map { AndroidSDK(root: $0, devicesFolder: devicesFolder) }
            ?? AndroidSDK.locate(devicesFolder: devicesFolder)
            ?? AndroidSDK(root: AndroidSDK.defaultRoot, devicesFolder: devicesFolder)
        let catalogs = (repositoryCatalog, imageCatalog)
        let configuration = configuration
        start(.preparing) { _ in
            let plan = try await AndroidInstallWork.plan(sdk, repository: catalogs.0, images: catalogs.1,
                                                         configuration: configuration)
            return plan.packages.isEmpty && !plan.createsDevice ? .done : .ready(plan)
        }
    }

    func install() {
        guard case .ready(let plan) = phase else { return }
        let first: Phase = plan.packages.first.map { .downloading($0.component, received: 0, total: plan.downloadSize) }
            ?? .creatingDevice
        let bases = [repositoryCatalog, imageCatalog]
        let devicesFolder = devicesFolder, configuration = configuration, availableSpace = availableSpace
        start(first) { report in
            try await AndroidInstallWork.install(plan, devicesFolder: devicesFolder, bases: bases,
                                                 configuration: configuration, availableSpace: availableSpace, report: report)
            return .done
        }
    }

    func cancel() {
        generation += 1
        task?.cancel()
        phase = .idle
    }

    private func start(_ first: Phase,
                       _ work: @escaping @Sendable (@escaping AndroidInstallWork.Report) async throws -> Phase) {
        generation += 1
        let run = generation
        let previous = task
        previous?.cancel()
        phase = first
        let report: AndroidInstallWork.Report = { [weak self] next, progress in
            await self?.report(next, progress: progress, run: run)
        }
        task = Task {
            await previous?.value
            guard run == generation else { return }
            let result: Phase
            do {
                result = try await work(report)
            } catch {
                result = .failed(error as? AndroidInstallError ?? .writing)
            }
            if run == generation { phase = result }
        }
    }

    private func report(_ next: Phase, progress: Bool, run: Int) {
        guard run == generation else { return }
        // Progress arrives on its own tasks and must not bring back a step that is over.
        if progress, case .downloading(let component, let received, _) = next {
            guard case .downloading(component, let shown, _) = phase, received >= shown else { return }
        }
        phase = next
    }
}

// MARK: - Work off the main actor

enum AndroidInstallWork {
    /// The second argument marks progress within a step, which may come late.
    typealias Report = @Sendable (AndroidInstaller.Phase, Bool) async -> Void

    static func availableSpace(_ folder: URL) -> Int64? {
        var url = folder
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" { url.deleteLastPathComponent() }
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // Some volumes that are not APFS answer 0 for important usage.
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    static func allows(_ url: URL, bases: [URL]) -> Bool {
        bases.contains { url.scheme == $0.scheme && url.host == $0.host && url.port == $0.port }
    }

    static func plan(_ sdk: AndroidSDK, repository: URL, images: URL,
                     configuration: URLSessionConfiguration) async throws -> AndroidInstallPlan {
        let missing = sdk.missing
        var packages: [AndroidPackage] = []
        var licenses: [AndroidLicense] = []
        func add(_ package: AndroidPackage?, from catalog: AndroidCatalog) throws {
            guard let package, let text = catalog.licenses[package.license], isLicenseName(package.license),
                  allows(package.url, bases: [repository, images]) else { throw AndroidInstallError.catalog }
            packages.append(package)
            if !licenses.contains(where: { $0.id == package.license }) {
                licenses.append(AndroidLicense(id: package.license, text: text))
            }
        }
        if missing.contains(.platformTools) || missing.contains(.emulator) {
            let catalog = try await catalog(repository, configuration: configuration)
            if missing.contains(.platformTools) { try add(catalog.tool(.platformTools, path: "platform-tools"), from: catalog) }
            if missing.contains(.emulator) { try add(catalog.tool(.emulator, path: "emulator"), from: catalog) }
        }
        if missing.contains(.systemImage) {
            let catalog = try await catalog(images, configuration: configuration)
            try add(catalog.newestImage(), from: catalog)
        }
        return AndroidInstallPlan(root: sdk.root, packages: packages, licenses: licenses,
                                  createsDevice: missing.contains(.device))
    }

    private static func catalog(_ url: URL, configuration: URLSessionConfiguration) async throws -> AndroidCatalog {
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
        } catch {
            throw AndroidInstallError.offline
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url.map({ allows($0, bases: [url]) }) == true,
              let catalog = AndroidCatalog(data, base: url) else { throw AndroidInstallError.catalog }
        return catalog
    }

    // MARK: Install

    static func install(_ plan: AndroidInstallPlan, devicesFolder: URL, bases: [URL],
                        configuration: URLSessionConfiguration, availableSpace: @Sendable (URL) -> Int64?,
                        report: @escaping Report) async throws {
        let files = FileManager.default
        let downloads = plan.root.appendingPathComponent(".d1v-downloads")
        func part(_ package: AndroidPackage) -> URL {
            downloads.appendingPathComponent(package.url.lastPathComponent + ".part")
        }
        let kept = plan.packages.reduce(Int64(0)) { $0 + min(fileSize(part($1)), $1.size) }
        let needed = max(0, plan.requiredSpace - kept)
        if let available = availableSpace(plan.root), available < needed {
            throw AndroidInstallError.space(needed: needed, available: available)
        }
        try files.createDirectory(at: downloads, withIntermediateDirectories: true)
        // Left by an app that closed while unpacking.
        for name in (try? files.contentsOfDirectory(atPath: downloads.path)) ?? [] where name.hasPrefix("unpack-") {
            try? files.removeItem(at: downloads.appendingPathComponent(name))
        }
        try accept(plan.licenses, root: plan.root)

        var before: Int64 = 0
        let total = plan.downloadSize
        for package in plan.packages {
            try Task.checkCancellation()
            let archive = part(package)
            let done = before
            await report(.downloading(package.component, received: done, total: total), false)
            try await AndroidDownload.fetch(package, to: archive, bases: bases, configuration: configuration) { received in
                Task { await report(.downloading(package.component, received: done + received, total: total), true) }
            }
            before += package.size
            try Task.checkCancellation()
            await report(.unpacking(package.component), false)
            try await unpack(package, archive: archive, root: plan.root, downloads: downloads)
        }

        try Task.checkCancellation()
        let sdk = AndroidSDK(root: plan.root, devicesFolder: devicesFolder)
        if sdk.missing.contains(.device) {
            await report(.creatingDevice, false)
            try createDevice(sdk)
        }
    }

    static func fileSize(_ file: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private static func isComplete(_ folder: URL, _ component: AndroidComponent) -> Bool {
        let files = FileManager.default
        return switch component {
        case .platformTools: files.isExecutableFile(atPath: folder.appendingPathComponent("adb").path)
        case .emulator: files.isExecutableFile(atPath: folder.appendingPathComponent("emulator").path)
        case .systemImage: files.fileExists(atPath: folder.appendingPathComponent("system.img").path)
        case .device: false
        }
    }

    private static func unpack(_ package: AndroidPackage, archive: URL, root: URL, downloads: URL) async throws {
        let files = FileManager.default
        let destination = root.appendingPathComponent(package.path.replacingOccurrences(of: ";", with: "/"))
        let temporary = downloads.appendingPathComponent("unpack-" + UUID().uuidString)
        try files.createDirectory(at: temporary, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: temporary) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", "--noqtn", archive.path, temporary.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                do { try process.run() } catch { continuation.resume(throwing: AndroidInstallError.unpack(package.component)) }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        try Task.checkCancellation()

        // The image's zip is named after its ABI, the others after the folder they become.
        let top = temporary.appendingPathComponent(destination.lastPathComponent)
        // attributesOfItem does not follow a symlink, which could point out of the temporary folder.
        guard status == 0,
              (try? files.attributesOfItem(atPath: top.path))?[.type] as? FileAttributeType == .typeDirectory,
              isComplete(top, package.component) else { throw AndroidInstallError.unpack(package.component) }

        if !isComplete(destination, package.component) {
            if (try? files.attributesOfItem(atPath: destination.path)) != nil {
                let name = "replaced-\(package.path.replacingOccurrences(of: ";", with: "-"))-\(Int(Date().timeIntervalSince1970 * 1000))"
                try files.moveItem(at: destination, to: downloads.appendingPathComponent(name))
            }
            try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.moveItem(at: top, to: destination)
        }
        try? files.removeItem(at: archive)
    }

    // MARK: Licenses

    private static func isLicenseName(_ id: String) -> Bool {
        !id.hasPrefix(".") && id.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil
    }

    /// sdkmanager hashes the text reflowed: runs of blanks are one space and the lines of a
    /// paragraph are joined, while blank lines stay.
    static func licenseHash(_ text: String) -> String {
        let normalised = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "[ \t]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?<=\\S)[ \t]*\n[ \t]*(?=\\S)", with: " ", options: .regularExpression)
        return hex(Insecure.SHA1.hash(data: Data(normalised.utf8)))
    }

    static func hex(_ digest: Insecure.SHA1.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func accept(_ licenses: [AndroidLicense], root: URL) throws {
        let folder = root.appendingPathComponent("licenses")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for license in licenses {
            let file = folder.appendingPathComponent(license.id)
            let hash = licenseHash(license.text)
            let existing = FileManager.default.fileExists(atPath: file.path) ? try String(contentsOf: file, encoding: .utf8) : ""
            if !existing.contains(hash) { try Data((existing + "\n" + hash).utf8).write(to: file, options: .atomic) }
        }
    }

    // MARK: Device

    static func createDevice(_ sdk: AndroidSDK) throws {
        let images = sdk.images
        // Wear, TV and car images do not suit a phone.
        let phone = images.last { path in
            let kind = path.split(separator: "/")[2]
            return kind.hasPrefix("google_apis") || kind == "default"
        }
        guard let image = phone ?? images.last else { throw AndroidInstallError.unpack(.systemImage) }
        let parts = image.split(separator: "/").map(String.init)
        let (target, kind, abi) = (parts[1], parts[2], parts[3])
        let playStore = kind.hasPrefix("google_apis_playstore")
        let tag = playStore ? "google_apis_playstore" : kind.hasPrefix("google_apis") ? "google_apis" : kind
        let display = playStore ? "Google Play" : tag == "google_apis" ? "Google APIs" : tag

        let files = FileManager.default
        try files.createDirectory(at: sdk.devicesFolder, withIntermediateDirectories: true)
        var name = "D1V_Phone", number = 1
        func url(_ suffix: String) -> URL { sdk.devicesFolder.appendingPathComponent(name + suffix) }
        while files.fileExists(atPath: url(".ini").path) || files.fileExists(atPath: url(".avd").path) {
            number += 1
            name = "D1V_Phone_\(number)"
        }
        let folder = url(".avd")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        let config = """
            PlayStore.enabled=\(playStore ? "yes" : "no")
            abi.type=\(abi)
            avd.ini.encoding=UTF-8
            disk.dataPartition.size=6G
            hw.accelerometer=yes
            hw.cpu.arch=\(abi == "x86_64" ? "x86_64" : "arm64")
            hw.cpu.ncore=4
            hw.device.manufacturer=Google
            hw.device.name=pixel_7
            hw.gpu.enabled=yes
            hw.gpu.mode=auto
            hw.initialOrientation=portrait
            hw.keyboard=yes
            hw.lcd.density=420
            hw.lcd.height=2400
            hw.lcd.width=1080
            hw.mainKeys=no
            hw.ramSize=2048
            image.sysdir.1=\(image)/
            tag.display=\(display)
            tag.id=\(tag)
            tag.ids=\(tag)
            target=\(target)

            """
        try Data(config.utf8).write(to: folder.appendingPathComponent("config.ini"), options: .atomic)
        // The .ini last: a device is listed only once it is whole.
        let ini = "avd.ini.encoding=UTF-8\npath=\(folder.path)\ntarget=\(target)\n"
        try Data(ini.utf8).write(to: url(".ini"), options: .withoutOverwriting)
    }
}

// MARK: - Download

/// One archive, streamed to disk and hashed as it arrives. What is on disk already is kept and
/// asked for no more.
private final class AndroidDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let package: AndroidPackage
    private let file: URL
    private let bases: [URL]
    private let progress: @Sendable (Int64) -> Void
    // Touched only on the session's serial queue once the task has started.
    private var handle: FileHandle
    private var digest: Insecure.SHA1
    private var received: Int64
    private var reported = Date.distantPast
    private var failure: AndroidInstallError?
    private var continuation: CheckedContinuation<Void, Error>?

    private init(_ package: AndroidPackage, file: URL, bases: [URL], handle: FileHandle, hash: Insecure.SHA1,
                 received: Int64, progress: @escaping @Sendable (Int64) -> Void) {
        self.package = package
        self.file = file
        self.bases = bases
        self.handle = handle
        self.digest = hash
        self.received = received
        self.progress = progress
    }

    static func fetch(_ package: AndroidPackage, to file: URL, bases: [URL], configuration: URLSessionConfiguration,
                      progress: @escaping @Sendable (Int64) -> Void) async throws {
        let files = FileManager.default
        if AndroidInstallWork.fileSize(file) > package.size { try files.removeItem(at: file) }
        if !files.fileExists(atPath: file.path) { try Data().write(to: file) }
        let handle = try FileHandle(forUpdating: file)
        defer { try? handle.close() }
        var hash = Insecure.SHA1()
        var offset: Int64 = 0
        while try autoreleasepool(invoking: {
            guard let data = try handle.read(upToCount: 1 << 20), !data.isEmpty else { return false }
            hash.update(data: data)
            offset += Int64(data.count)
            return true
        }) { try Task.checkCancellation() }

        let download = AndroidDownload(package, file: file, bases: bases, handle: handle, hash: hash,
                                       received: offset, progress: progress)
        if offset < package.size {
            try await download.run(configuration)
        }
        guard download.received == package.size,
              AndroidInstallWork.hex(download.digest.finalize()) == package.sha1.lowercased() else {
            try? files.removeItem(at: file)
            throw AndroidInstallError.checksum(package.component)
        }
    }

    private func run(_ configuration: URLSessionConfiguration) async throws {
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: package.url, cachePolicy: .reloadIgnoringLocalCacheData)
        if received > 0 { request.setValue("bytes=\(received)-", forHTTPHeaderField: "Range") }
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// The file cannot be continued, so it goes.
    private func discard() {
        try? FileManager.default.removeItem(at: file)
        failure = .checksum(package.component)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map { AndroidInstallWork.allows($0, bases: bases) } == true ? request : nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        switch http?.statusCode {
        case 206 where http?.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes \(received)-") == true:
            break
        case 200:
            // The server sends it all, whatever Range asked for.
            do {
                try handle.truncate(atOffset: 0)
                try handle.seek(toOffset: 0)
                digest = Insecure.SHA1()
                received = 0
            } catch {
                failure = .writing
            }
        case 206, 416:
            discard()
        default:
            failure = .catalog
        }
        completionHandler(failure == nil ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        guard received + Int64(data.count) <= package.size else {
            discard()
            return dataTask.cancel()
        }
        do {
            try handle.write(contentsOf: data)
        } catch {
            failure = .writing
            return dataTask.cancel()
        }
        digest.update(data: data)
        received += Int64(data.count)
        if Date().timeIntervalSince(reported) >= 0.2 || received == package.size {
            reported = Date()
            progress(received)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let failure {
            continuation?.resume(throwing: failure)
        } else if let error {
            let cancelled = (error as? URLError)?.code == .cancelled
            continuation?.resume(throwing: cancelled ? CancellationError() : AndroidInstallError.offline as Error)
        } else {
            continuation?.resume()
        }
        continuation = nil
    }
}

// MARK: - Catalog

/// The parts of one of Google's repository2/sys-img2 files that an install needs.
struct AndroidCatalog {
    struct Archive {
        var url = "", sha1 = "", system: String?, arch: String?
        var size: Int64 = 0
    }
    struct Package {
        var path = "", name = "", license = "", channel = "channel-0", obsolete = false, preview = false
        var revision: [Int] = []
        var archives: [Archive] = []
    }

    let base: URL
    var licenses: [String: String] = [:]
    var packages: [Package] = []

    init?(_ data: Data, base: URL) {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse(), !reader.packages.isEmpty else { return nil }
        self.base = base
        licenses = reader.licenses
        packages = reader.packages
    }

    static var hostArch: String {
        #if arch(arm64)
        "aarch64"
        #else
        "x64"
        #endif
    }

    func tool(_ component: AndroidComponent, path: String) -> AndroidPackage? {
        newest(component, packages.compactMap { $0.path == path ? ($0, []) : nil })
    }

    /// The newest Google APIs image of a released, whole-numbered Android.
    func newestImage() -> AndroidPackage? {
        newest(.systemImage, packages.compactMap { package in
            let parts = package.path.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 4, parts[0] == "system-images", parts[2] == "google_apis", parts[3] == AndroidSDK.abi,
                  parts[1].hasPrefix("android-"), let level = Int(parts[1].dropFirst(8)),
                  parts[1] == "android-\(level)" else { return nil }
            return (package, [level])
        })
    }

    /// The highest of the stable packages that have an archive for this Mac, by `rank`, then revision.
    private func newest(_ component: AndroidComponent, _ found: [(Package, [Int])]) -> AndroidPackage? {
        let usable = found.compactMap { package, rank -> ([Int], Package, Archive)? in
            guard package.channel == "channel-0", !package.obsolete, !package.preview,
                  let archive = package.archives.first(where: {
                      ($0.system ?? "macosx") == "macosx" && ($0.arch ?? Self.hostArch) == Self.hostArch
                  }) else { return nil }
            return (rank + package.revision, package, archive)
        }
        guard let (_, package, archive) = usable.max(by: { $0.0.lexicographicallyPrecedes($1.0) }),
              let url = URL(string: archive.url, relativeTo: base)?.absoluteURL, url.pathExtension == "zip",
              archive.size > 0, archive.sha1.count == 40 else { return nil }
        return AndroidPackage(component: component, path: package.path, name: package.name, url: url,
                              size: archive.size, sha1: archive.sha1, license: package.license,
                              revision: package.revision.map(String.init).joined(separator: "."))
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var licenses: [String: String] = [:]
        var packages: [Package] = []
        private var stack: [String] = []
        private var text = ""
        private var license = ""
        private var package: Package?
        private var archive: Archive?
        private var checksum = "sha1"

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            stack.append(element)
            text = ""
            switch element {
            case "license": license = attributes["id"] ?? ""
            case "remotePackage":
                package = Package(path: attributes["path"] ?? "", obsolete: attributes["obsolete"] == "true")
            case "obsolete": package?.obsolete = true
            case "uses-license": package?.license = attributes["ref"] ?? ""
            case "channelRef": package?.channel = attributes["ref"] ?? ""
            case "archive": archive = Archive()
            case "checksum": checksum = attributes["type"] ?? "sha1"
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            stack.removeLast()
            let parent = stack.last
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            text = ""
            switch (parent, element) {
            case (_, "license"): licenses[license] = value
            case ("revision", "major"), ("revision", "minor"), ("revision", "micro"):
                // min-revision of a dependency has the same children under another name.
                package?.revision.append(Int(value) ?? 0)
            case ("remotePackage", "display-name"): package?.name = value
            case ("type-details", "codename"): package?.preview = !value.isEmpty
            // Only `complete`: patches have a size and address of their own.
            case ("complete", "size"): archive?.size = Int64(value) ?? 0
            case ("complete", "checksum"): if checksum == "sha1" { archive?.sha1 = value }
            case ("complete", "url"): archive?.url = value
            case ("archive", "host-os"): archive?.system = value
            case ("archive", "host-arch"): archive?.arch = value
            case (_, "archive"):
                if let archive { package?.archives.append(archive) }
                archive = nil
            case (_, "remotePackage"):
                if let package { packages.append(package) }
                package = nil
            default: break
            }
        }
    }
}
#endif
