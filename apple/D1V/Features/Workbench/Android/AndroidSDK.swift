#if os(macOS)
import Foundation

/// What a Mac needs before an Android device can be shown, in the order it is installed.
enum AndroidComponent: String, CaseIterable, Sendable {
    /// `adb`.
    case platformTools
    case emulator
    /// Android itself, for the emulator to run.
    case systemImage
    /// A virtual device that uses the image.
    case device
}

/// The Android SDK on this Mac. D1V uses the one that is there, whoever installed it.
struct AndroidSDK: Equatable, Sendable {
    let root: URL
    /// Where the virtual devices are.
    var devicesFolder: URL = AndroidSDK.defaultDevicesFolder

    static let folderKey = "android.sdk.folder"

    var adb: URL { root.appendingPathComponent("platform-tools/adb") }
    var emulator: URL { root.appendingPathComponent("emulator/emulator") }

    /// Where Android Studio puts it, and so where D1V installs it when there is none.
    static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Android/sdk")
    }

    static var defaultDevicesFolder: URL {
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["ANDROID_AVD_HOME"], !path.isEmpty { return URL(fileURLWithPath: path) }
        if let path = environment["ANDROID_USER_HOME"], !path.isEmpty {
            return URL(fileURLWithPath: path).appendingPathComponent("avd")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".android/avd")
    }

    /// The folders looked in, the most specific first. An app opened from the Finder does not get
    /// the shell's ANDROID_HOME, so the usual places are looked in too.
    static func candidates(chosen: String? = UserDefaults.standard.string(forKey: folderKey),
                           environment: [String: String] = ProcessInfo.processInfo.environment,
                           home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        var paths = [chosen, environment["ANDROID_HOME"], environment["ANDROID_SDK_ROOT"]].compactMap { $0 }.filter { !$0.isEmpty }
        paths += [home.appendingPathComponent("Library/Android/sdk").path,
                  "/opt/homebrew/share/android-commandlinetools", "/usr/local/share/android-commandlinetools",
                  home.appendingPathComponent("Android/Sdk").path]
        var seen = Set<String>()
        return paths.map { URL(fileURLWithPath: $0).standardizedFileURL }.filter { seen.insert($0.path).inserted }
    }

    /// The most complete SDK found: a folder with only `adb` must not hide one that can run a
    /// device. Nil when there is none at all.
    static func locate(in folders: [URL] = candidates(), devicesFolder: URL = defaultDevicesFolder) -> AndroidSDK? {
        let found = folders.map { AndroidSDK(root: $0, devicesFolder: devicesFolder) }
            .filter { !$0.missing.isSuperset(of: [.platformTools, .emulator, .systemImage]) }
        return found.enumerated().min {
            ($0.element.missing.count, $0.offset) < ($1.element.missing.count, $1.offset)
        }?.element
    }

    var missing: Set<AndroidComponent> {
        var result = Set<AndroidComponent>()
        let files = FileManager.default
        if !files.isExecutableFile(atPath: adb.path) { result.insert(.platformTools) }
        if !files.isExecutableFile(atPath: emulator.path) { result.insert(.emulator) }
        if images.isEmpty { result.insert(.systemImage) }
        if devices.isEmpty { result.insert(.device) }
        return result
    }

    /// The images this Mac's processor can run, as paths below `root`, the newest Android last.
    var images: [String] {
        let files = FileManager.default
        let base = root.appendingPathComponent("system-images")
        func names(_ url: URL) -> [String] { (try? files.contentsOfDirectory(atPath: url.path)) ?? [] }
        var result: [String] = []
        for version in names(base) {
            for kind in names(base.appendingPathComponent(version)) {
                let path = "system-images/\(version)/\(kind)/\(Self.abi)"
                if files.fileExists(atPath: root.appendingPathComponent(path + "/system.img").path) { result.append(path) }
            }
        }
        return result.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static var abi: String {
        #if arch(arm64)
        "arm64-v8a"
        #else
        "x86_64"
        #endif
    }

    /// Names of the virtual devices whose image is still there.
    var devices: [String] {
        let files = FileManager.default
        let entries = (try? files.contentsOfDirectory(atPath: devicesFolder.path)) ?? []
        return entries.filter { $0.hasSuffix(".ini") }.compactMap { entry in
            guard let settings = Self.settings(devicesFolder.appendingPathComponent(entry)) else { return nil }
            let name = String(entry.dropLast(4))
            var folder = settings["path"].map { URL(fileURLWithPath: $0) } ?? devicesFolder.appendingPathComponent(name + ".avd")
            if !files.fileExists(atPath: folder.path) { folder = devicesFolder.appendingPathComponent(name + ".avd") }
            guard let config = Self.settings(folder.appendingPathComponent("config.ini")),
                  let image = config["image.sysdir.1"],
                  files.fileExists(atPath: URL(fileURLWithPath: image, relativeTo: root.appendingPathComponent("/", isDirectory: true)).path)
            else { return nil }
            return name
        }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The `key=value` lines of an .ini file.
    static func settings(_ file: URL) -> [String: String]? {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        var result: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let split = line.firstIndex(of: "=") else { continue }
            result[line[..<split].trimmingCharacters(in: .whitespaces)] =
                line[line.index(after: split)...].trimmingCharacters(in: .whitespaces)
        }
        return result
    }
}
#endif
