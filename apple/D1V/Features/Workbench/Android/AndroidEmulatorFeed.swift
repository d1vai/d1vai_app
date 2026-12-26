#if os(macOS)
import AppKit
import Observation

/// What the Android tab shows: what is installed, the devices, and the screen of the chosen one.
/// Watches only while the tab is visible; the emulator itself goes on without it.
@Observable @MainActor
final class AndroidEmulatorFeed {
    struct Device: Identifiable, Equatable, Sendable {
        let name: String
        var running: AndroidEmulator?
        var id: String { name }
        /// The names files are given, as people read them.
        var title: String { name.replacingOccurrences(of: "_", with: " ") }
    }

    private struct State: Sendable {
        let sdk: AndroidSDK?
        let missing: Set<AndroidComponent>
        let devices: [Device]
    }

    private(set) var loading = true
    private(set) var sdk: AndroidSDK?
    private(set) var missing: Set<AndroidComponent> = []
    private(set) var devices: [Device] = []
    private(set) var selected: String?
    private(set) var connection: AndroidConnection?
    private(set) var image: NSImage?
    private(set) var rotation = 0
    /// False while Android itself still starts.
    private(set) var booted = false
    /// The device we started and when, until it shows up.
    private(set) var starting: (name: String, since: Date)?
    private(set) var startFailed = false

    @ObservationIgnored private var session: LocalSessionID?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private let look: @Sendable () -> (AndroidSDK?, [AndroidEmulator])

    init(look: @escaping @Sendable () -> (AndroidSDK?, [AndroidEmulator]) = { (AndroidSDK.locate(), AndroidEmulator.running()) }) {
        self.look = look
    }

    private var deviceKey: String { "android.device." + (session ?? "") }
    var device: Device? { devices.first { $0.name == selected } }
    /// An emulator that runs can be shown whatever else is missing.
    var needsSetup: Bool { !loading && !missing.isEmpty && !devices.contains { $0.running != nil } }

    func attach(_ session: LocalSessionID) {
        guard work == nil || self.session != session else { return }
        detach()
        self.session = session
        selected = UserDefaults.standard.string(forKey: deviceKey)
        restart()
    }

    func detach() {
        work?.cancel()
        work = nil
        disconnect()
    }

    func choose(_ name: String) {
        UserDefaults.standard.set(name, forKey: deviceKey)
        guard selected != name else { return }
        selected = name
        startFailed = false
        restart()
    }

    /// Looks again at once, after something was installed or a folder was chosen.
    func restart(startingDevice: Bool = false) {
        work?.cancel()
        disconnect()
        work = Task {
            if startingDevice {
                await refresh()
                if !Task.isCancelled { start() }
            }
            await watch()
        }
    }

    func start() {
        guard let sdk, let device, device.running == nil, starting == nil else { return }
        startFailed = false
        do {
            try AndroidEmulator.start(device.name, sdk: sdk)
            starting = (device.name, .now)
        } catch { startFailed = true }
    }

    func stop() {
        guard let sdk, let running = device?.running else { return }
        Task {
            _ = try? await SimulatorBridge.run(["-s", running.serial, "emu", "kill"], executable: sdk.adb.path)
            restart()
        }
    }

    private func disconnect() {
        connection?.close()
        connection = nil
        image = nil
        booted = false
        rotation = 0
    }

    private func watch() async {
        while !Task.isCancelled {
            await refresh()
            guard !Task.isCancelled else { return }
            if let running = device?.running { await show(running) }
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: .seconds(starting == nil ? 2 : 1))
        }
    }

    private func refresh() async {
        let look = look
        let state = await Task.detached(priority: .userInitiated) { () -> State in
            let (sdk, running) = look()
            var devices = (sdk?.devices ?? []).map { name in Device(name: name, running: running.first { $0.name == name }) }
            devices += running.filter { one in !devices.contains { $0.name == one.name } }.map { Device(name: $0.name, running: $0) }
            return State(sdk: sdk, missing: sdk?.missing ?? Set(AndroidComponent.allCases), devices: devices)
        }.value
        guard !Task.isCancelled else { return }
        // Only changes are set: each one draws the tab again.
        if sdk != state.sdk { sdk = state.sdk }
        if missing != state.missing { missing = state.missing }
        if devices != state.devices { devices = state.devices }
        if loading { loading = false }
        if device == nil || (device?.running == nil && starting == nil && UserDefaults.standard.string(forKey: deviceKey) == nil) {
            let next = (devices.first { $0.running != nil } ?? devices.first)?.name
            if selected != next { selected = next }
        }
        if let starting {
            if devices.contains(where: { $0.name == starting.name && $0.running != nil }) { self.starting = nil }
            else if starting.since.timeIntervalSinceNow < -60 { self.starting = nil; startFailed = true }
        }
    }

    /// Until the emulator or the connection ends.
    private func show(_ running: AndroidEmulator) async {
        guard let connection = try? await Task.detached(operation: { try AndroidConnection(running) }).value else { return }
        guard !Task.isCancelled else { return connection.close() }
        self.connection = connection
        let boot = Task { [weak self] in
            while !Task.isCancelled {
                if (try? await connection.booted()) == true {
                    if self?.connection === connection { self?.booted = true }
                    return
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        defer { boot.cancel() }
        for await frame in connection.frames() {
            guard !Task.isCancelled, self.connection === connection else { return }
            if rotation != frame.rotation { rotation = frame.rotation }
            image = NSImage(cgImage: frame.image, size: .zero)
        }
        if self.connection === connection { disconnect() }
    }
}
#endif
