#if os(macOS) && DIRECT_DISTRIBUTION
import AppKit
import CryptoKit
import SwiftUI

struct DesktopFeed: Decodable {
    struct Asset: Decodable {
        let arch: String
        let size: Int
        let sha256: String
        let url: URL
    }
    let schema: Int
    let product: String
    let version: String
    let installers: [Asset]
    var forceUpdate: Bool? = nil

    static func newer(_ next: String, than current: String) -> Bool {
        func parts(_ value: String) -> [Int]? {
            let fields = value.split(separator: ".", omittingEmptySubsequences: false)
            guard fields.count == 3, fields.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) && Int($0) != nil }) else { return nil }
            return fields.compactMap { Int($0) }
        }
        guard let a = parts(current), let b = parts(next) else { return false }
        return a.lexicographicallyPrecedes(b)
    }

    /// The repository was renamed from d1vai_app to d1v-app; feeds keep naming the old one for
    /// the versions that know no other, and GitHub redirects it.
    private static func releasePaths(_ version: String) -> [String] {
        ["d1v-app", "d1vai_app"].flatMap { repo in
            ["macos-v", "v"].map { "/d1vai/\(repo)/releases/download/\($0)\(version)/" }
        }
    }

    func offer(current: String, arch: String) -> Asset? {
        guard schema == 1, product == "d1v-macos", Self.newer(version, than: current) else { return nil }
        return installers.first {
            $0.arch == arch && (1...1_073_741_824).contains($0.size) && $0.sha256.count == 64 &&
            $0.sha256.allSatisfy(\.isHexDigit) && $0.url.scheme == "https" && (($0.url.host == "github.com" &&
            Self.releasePaths(version).contains(where: $0.url.path.hasPrefix)) ||
             ($0.url.host == "storage.d1v.ai" && $0.url.path.hasPrefix("/public/files/") &&
              UUID(uuidString: $0.url.lastPathComponent) != nil))
        }
    }
}

enum MacInstaller {
    struct Staged {
        let version: String
        let bundle: URL
        var mandatory = false
    }
    static let installed = Bundle.main.bundleURL
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    #if arch(arm64)
    static let arch = "arm64"
    #else
    static let arch = "x64"
    #endif

    /// A newer version for this Mac.
    struct Found: Sendable {
        let version: String
        let asset: DesktopFeed.Asset
        let mandatory: Bool
    }

    /// Asks the server; nil when this is the newest version.
    static func find() async throws -> Found? {
        let endpoint = URL(string: "https://api.d1v.ai/api/desktop/updates/macos")!
        let request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 262144 else { throw URLError(.badServerResponse) }
        return try found(in: JSONDecoder().decode(DesktopFeed.self, from: data), current: version, arch: arch)
    }

    static func found(in feed: DesktopFeed, current: String, arch: String) throws -> Found? {
        if let asset = feed.offer(current: current, arch: arch) {
            return Found(version: feed.version, asset: asset, mandatory: feed.forceUpdate == true)
        }
        // Newer, but without a usable installer: that is not "up to date".
        if DesktopFeed.newer(feed.version, than: current) { throw URLError(.resourceUnavailable) }
        return nil
    }

    static func download(_ found: Found) async throws -> Staged {
        let asset = found.asset
        let (file, download) = try await URLSession.shared.download(from: asset.url)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (download as? HTTPURLResponse)?.statusCode == 200, download.url?.scheme == "https",
              try matches(file, asset) else { throw CocoaError(.fileReadCorruptFile) }
        try Task.checkCancellation()
        var next = try stage(file, version: found.version, target: installed)
        next.mandatory = found.mandatory
        return next
    }

    static func matches(_ file: URL, _ asset: DesktopFeed.Asset) throws -> Bool {
        guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == asset.size else { return false }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined() == asset.sha256.lowercased()
    }

    private static func run(_ path: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
    }

    static func validate(_ bundle: URL, version: String) throws {
        let requirement = #"anchor apple generic and identifier "ai.d1v.d1vaiapp" and certificate leaf[subject.OU] = "UYKKNPYQCG" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"#
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R=" + requirement, bundle.path])
        try run("/usr/sbin/spctl", ["--assess", "--type", "execute", bundle.path])
        guard let app = Bundle(url: bundle), app.infoDictionary?["CFBundleShortVersionString"] as? String == version,
              app.executableArchitectures?.contains(NSNumber(value: arch == "arm64" ? CPU_TYPE_ARM64 : CPU_TYPE_X86_64)) == true,
              FileManager.default.isExecutableFile(atPath: bundle.appendingPathComponent("Contents/Helpers/d1vd").path) else {
            throw CocoaError(.executableLoad)
        }
    }

    static func stage(_ file: URL, version: String, target: URL) throws -> Staged {
        let fm = FileManager.default
        let mount = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: mount, withIntermediateDirectories: false)
        defer { _ = rmdir(mount.path) }
        try run("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, file.path])
        defer { try? run("/usr/bin/hdiutil", ["detach", mount.path]) }
        let source = mount.appendingPathComponent("D1V.app")
        guard try source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { throw CocoaError(.fileReadCorruptFile) }
        let dir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        let copy = dir.appendingPathComponent("D1V.app")
        do {
            try run("/usr/bin/ditto", [source.path, copy.path])
            try validate(copy, version: version)
            return Staged(version: version, bundle: copy)
        } catch {
            try? fm.removeItem(at: dir)
            throw error
        }
    }

    // Keep the old bundle intact until the swap succeeds. Both paths are on the same volume.
    static func swap(_ first: URL, _ second: URL) throws {
        guard renamex_np(first.path, second.path, UInt32(RENAME_SWAP)) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    // Only stop the old helper inside the swapped-out app. Standalone CLI daemons
    // and other D1V installations must keep running.
    static func bundledProcesses(in bundle: URL) -> [pid_t] {
        let path = bundle.resolvingSymlinksInPath().appendingPathComponent("Contents/Helpers/d1vd").path
        let capacity = Int(proc_listallpids(nil, 0)) + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let n = proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.size))
        var buffer = [CChar](repeating: 0, count: 4096)
        return pids.prefix(max(0, Int(n))).filter { pid in
            pid > 1 && proc_pidpath(pid, &buffer, 4096) > 0 && String(cString: buffer) == path
        }
    }

    @MainActor static func relaunch(_ next: Staged) throws {
        // The path of an executing binary can lag behind RENAME_SWAP. Capture
        // the installed helper before swapping so its socket cannot outlive it.
        let oldAgents = bundledProcesses(in: installed)
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", """
        while kill -0 "$1" 2>/dev/null; do /bin/sleep 0.25; done
        app="$2"
        shift 2
        for agent in "$@"; do
            count=0
            while kill -0 "$agent" 2>/dev/null && [ "$count" -lt 50 ]; do
                /bin/sleep 0.1
                count=$((count + 1))
            done
        done
        /usr/bin/open "$app"
        """, "d1v-relaunch", String(getpid()), installed.path] + oldAgents.map { String($0) }
        try swap(next.bundle, installed)
        do { try helper.run() }
        catch { try swap(next.bundle, installed); throw error }
        for pid in oldAgents { kill(pid, SIGTERM) }
        try? FileManager.default.trashItem(at: next.bundle, resultingItemURL: nil)
        NSApp.terminate(nil)
    }
}

@Observable @MainActor final class UpdateCenter {
    static let shared = UpdateCenter()
    var ready: MacInstaller.Staged?
    var waiting = false
    var installing = false
    var required = false
    var confirm = false
    var failed = false
    /// What the last check came to, for the button in Settings › About.
    enum Check: Equatable {
        case idle, checking
        case downloading(String)
        case upToDate, failed
    }
    private(set) var state: Check = .idle
    private var checking = false
    /// The user asked: say how it went. Background checks stay quiet about it.
    private var asked = false

    func check(asked: Bool = false,
               find: () async throws -> MacInstaller.Found? = MacInstaller.find,
               download: (MacInstaller.Found) async throws -> MacInstaller.Staged = MacInstaller.download) async {
        if asked { self.asked = true }
        guard ready == nil, !checking else { return }
        checking = true
        state = .checking
        var outcome = Check.upToDate
        do {
            if let found = try await find() {
                state = .downloading(found.version)
                ready = try await download(found)
                required = found.mandatory
                outcome = .idle
            }
        } catch {
            NSLog("D1V update: %@", error.localizedDescription)
            outcome = .failed
        }
        state = self.asked ? outcome : .idle
        self.asked = false
        checking = false
    }

    func monitor() async {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              !MacInstaller.installed.path.hasPrefix("/Volumes/") else { return }
        while !Task.isCancelled {
            if let ready, !FileManager.default.fileExists(atPath: ready.bundle.path) {
                self.ready = nil
                waiting = false
            }
            await check()
            do { try await Task.sleep(for: .seconds(4 * 3600)) } catch { return }
        }
    }

    func install(store: LocalAgentStore, force: Bool = false) {
        guard let ready, !installing else { return }
        if !force && UpdateWork(store).busy { confirm = true; return }
        installing = true
        waiting = false
        Task {
            defer { installing = false }
            do {
                try await Task.detached { try MacInstaller.validate(ready.bundle, version: ready.version) }.value
                if !force && UpdateWork(store).busy { confirm = true; return }
                try MacInstaller.relaunch(ready)
                self.ready = nil
            } catch {
                failed = true
            }
        }
    }
}

/// Settings › About: checks for a new version now, and installs the one that is ready.
struct UpdateCheckButton: View {
    let store: LocalAgentStore
    @Environment(\.openWindow) private var openWindow
    @State private var updates = UpdateCenter.shared

    var body: some View {
        VStack(spacing: DS.Spacing.xs) {
            if let release = updates.ready {
                Button("Relaunch to update") {
                    // The question about running work belongs to the main window.
                    if UpdateWork(store).busy { openWindow(id: "main") }
                    updates.install(store: store)
                }
                .buttonStyle(.borderedProminent)
                .disabled(updates.installing || updates.waiting)
                Text("D1V \(release.version) is ready to install.").foregroundStyle(.secondary)
            } else {
                Button("Check for Updates") { Task { await updates.check(asked: true) } }
                    .disabled(working)
                status
            }
        }
        .font(.subheadline)
    }

    private var working: Bool {
        switch updates.state {
        case .checking, .downloading: true
        case .idle, .upToDate, .failed: false
        }
    }

    @ViewBuilder private var status: some View {
        switch updates.state {
        case .idle:
            EmptyView()
        case .checking:
            progress(Text("Checking for updates…"))
        case .downloading(let version):
            progress(Text("Downloading D1V \(version)…"))
        case .upToDate:
            Label("D1V is up to date.", systemImage: "checkmark.circle").foregroundStyle(.secondary)
        case .failed:
            Label("Could not get the update. Check your connection and try again.", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
        }
    }

    private func progress(_ text: Text) -> some View {
        HStack(spacing: DS.Spacing.xs) {
            ProgressView().controlSize(.small)
            text.foregroundStyle(.secondary)
        }
    }
}

struct UpdateWork {
    let sessions: [LocalSessionInfo]
    let active: Int
    let tasks: Int
    let uncertain: Bool
    var busy: Bool { active > 0 || tasks > 0 || uncertain }

    @MainActor init(_ store: LocalAgentStore) {
        let running = store.sessions.filter { $0.state == .running || $0.state == .waiting }
        active = running.count
        tasks = store.activeTaskCount
        uncertain = !store.connection.isConnected && store.connection != .idle
        sessions = running + store.sessions.filter { $0.state != .running && $0.state != .waiting && store.activeTaskCountBySession[$0.id] != nil }
    }
}
#endif

#if os(macOS) && DIRECT_DISTRIBUTION
struct UpdateFooter: View {
    let store: LocalAgentStore
    @Environment(AppRouter.self) private var router
    @State private var updates = UpdateCenter.shared

    var body: some View {
        VStack(spacing: 0) {
            if let release = updates.ready {
                Button {
                    if updates.waiting { updates.waiting = false; updates.required = release.mandatory }
                    else { updates.install(store: store) }
                } label: {
                    HStack {
                        if updates.installing { ProgressView().controlSize(.small) }
                        if updates.waiting { Text("Waiting for work · Cancel") }
                        else { Text("Relaunch to update") }
                        Spacer()
                        Image(systemName: updates.waiting ? "xmark" : "arrow.right")
                    }
                    .font(.system(size: 13, weight: .medium)).padding(12)
                    .background(.background, in: .rect(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.14)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(updates.installing)
                .help(Text(verbatim: "D1V " + release.version))
                .padding(.horizontal, 10).padding(.vertical, 8)
                .onChange(of: updates.waiting && !UpdateWork(store).busy) { _, done in
                    if done { updates.install(store: store) }
                }
            }
        }
        .task { await updates.monitor() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            if !updates.installing, let bundle = updates.ready?.bundle {
                try? FileManager.default.removeItem(at: bundle.deletingLastPathComponent())
            }
        }
        .sheet(isPresented: $updates.required, onDismiss: {
            if updates.ready?.mandatory == true && !updates.waiting && !updates.installing {
                updates.install(store: store)
            }
        }) {
            VStack(alignment: .leading, spacing: 14) {
                Label("Required update", systemImage: "arrow.down.circle").font(.title2.bold())
                Text(verbatim: "D1V " + (updates.ready?.version ?? "")).foregroundStyle(.secondary)
                Text("Install the required version to continue using D1V.")
                HStack {
                    Spacer()
                    Button("Relaunch to update") { updates.required = false }.keyboardShortcut(.defaultAction)
                }
            }.padding(24).frame(width: 420).interactiveDismissDisabled()
        }
        .alert("Could not install the update", isPresented: $updates.failed) {
            Button("OK") { updates.required = updates.ready?.mandatory == true }
        } message: { Text("Check that D1V is in a writable Applications folder and try again.") }
        .sheet(isPresented: $updates.confirm) {
            let work = UpdateWork(store)
            VStack(alignment: .leading, spacing: 16) {
                Text("D1V is still working").font(.title2.bold())
                if work.uncertain { Text("The local agent is disconnected. Some work may still be running.") }
                Text("Restarting may interrupt these sessions and background tasks.").foregroundStyle(.secondary)
                HStack {
                    Text("Sessions")
                    Text(verbatim: String(work.active)).bold()
                    Divider().frame(height: 12)
                    Text("Background Tasks")
                    Text(verbatim: String(work.tasks)).bold()
                }
                if !work.sessions.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(work.sessions, id: \.id) { session in
                                Button {
                                    if updates.ready?.mandatory == true { updates.waiting = true }
                                    updates.confirm = false
                                    LocalSessionActions.select(session.id, store: store, router: router)
                                } label: { Text(verbatim: session.title).lineLimit(1) }
                                .buttonStyle(.link)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(height: min(150, CGFloat(work.sessions.count) * 28))
                }
                HStack {
                    Spacer()
                    if updates.ready?.mandatory != true {
                        Button("Cancel") { updates.confirm = false }.keyboardShortcut(.cancelAction)
                    }
                    Button("Wait for D1V") {
                        updates.confirm = false
                        if work.busy { updates.waiting = true } else { updates.install(store: store) }
                    }.keyboardShortcut(.defaultAction)
                    Button("Update anyway", role: .destructive) {
                        updates.confirm = false
                        updates.install(store: store, force: true)
                    }
                }
            }.padding(24).frame(width: 470).interactiveDismissDisabled(updates.ready?.mandatory == true)
        }
    }
}
#endif
