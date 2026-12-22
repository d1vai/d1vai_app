#if os(macOS)
import AppKit
import Observation

/// One feed per workbench window. A tab and its miniature are two presentations
/// of this feed. No connection or image survives dismissal or a background scene.
@Observable @MainActor
final class SimulatorFeed {
    private(set) var owner: LocalSessionID?
    private(set) var devices: [SimulatorBridge.Device] = []
    private(set) var selected: String?
    private(set) var connection: SimulatorBridge.Connection?
    private(set) var rotation: UInt8 = 0
    private(set) var image: NSImage?
    private(set) var loading = true
    /// Tries since the controls were last connected. They cannot connect until iOS has
    /// finished starting, and a busy Mac can drop them.
    private(set) var attempts = 0
    var isConnecting: Bool { connection == nil && attempts < 30 }
    var problem: String?

    @ObservationIgnored private var presenter: UUID?
    /// Every view that shows the screen, the latest last. The floating preview and the side
    /// panel can both be there for a moment, in either order.
    @ObservationIgnored private var shown: [(token: UUID, compact: Bool)] = []
    @ObservationIgnored private var compact = false
    @ObservationIgnored private var target: String?
    @ObservationIgnored private var capture: Task<Void, Never>?
    @ObservationIgnored private var refresh: Task<Void, Never>?
    @ObservationIgnored private var release: Task<Void, Never>?
    private var deviceKey: String { "simulator.device." + (owner ?? "") }
    var device: SimulatorBridge.Device? { devices.first { $0.id == selected } }

    func attach(_ token: UUID, session: LocalSessionID, target: String?, compact: Bool) {
        release?.cancel()
        shown.removeAll { $0.token == token }
        shown.append((token, compact))
        if owner == session, target == nil || target == selected || target == self.target {
            presenter = token
            if self.compact != compact {
                self.compact = compact
                connection?.send(compact ? "compact" : "full")
            }
            return
        }
        stop()
        owner = session
        presenter = token
        self.target = target
        self.compact = compact
        let preferred = target ?? UserDefaults.standard.string(forKey: deviceKey)
        start(preferred)
    }

    func detach(_ token: UUID, background: Bool = false) {
        shown.removeAll { $0.token == token }
        guard presenter == token else { return }
        if background { stop(); return }
        if let other = shown.last {
            presenter = other.token
            if compact != other.compact {
                compact = other.compact
                connection?.send(compact ? "compact" : "full")
            }
            return
        }
        // SwiftUI can dismantle the old presentation before mounting the new one.
        release = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            if self?.presenter == token { self?.stop() }
        }
    }

    private func stop() {
        capture?.cancel()
        refresh?.cancel()
        release?.cancel()
        capture = nil
        refresh = nil
        release = nil
        presenter = nil
        owner = nil
        selected = nil
        devices = []
        connection = nil
        image = nil
        problem = nil
        loading = true
    }

    func choose(_ id: String) {
        target = id
        UserDefaults.standard.set(id, forKey: deviceKey)
        if selected != id { start(id) }
    }

    func retry() { start(selected ?? target) }

    private func start(_ id: String?) {
        capture?.cancel()
        refresh?.cancel()
        selected = id
        image = nil
        connection = nil
        problem = nil
        attempts = 0
        loading = true
        capture = Task { await watch(id) }
    }

    private func refreshList() {
        refresh?.cancel()
        refresh = Task {
            while !Task.isCancelled {
                await discover()
                do { try await Task.sleep(for: .seconds(device?.state == "Booted" ? 12 : 4)) }
                catch { return }
            }
        }
    }

    func discover() async {
        guard let list = try? await SimulatorBridge.devices(), !Task.isCancelled else {
            if !Task.isCancelled { loading = false }
            return
        }
        let previous = device
        devices = list
        let booted = list.filter { $0.state == "Booted" }
        if let device, device.state == "Booted" {
            if previous?.state != "Booted" { start(device.id) }
            return
        }
        if previous?.state == "Booted" { capture?.cancel(); image = nil; connection = nil }
        loading = false
        if device != nil && !compact { return }
        if let match = booted.first(where: { $0.id == target }) ?? (target == nil && booted.count == 1 ? booted.first : nil) {
            start(match.id)
        } else {
            selected = compact || !booted.isEmpty ? nil : list.first?.id
        }
    }

    private func watch(_ id: String?) async {
        // The helper resolves the target from its own device set. Populate the
        // complete chooser later, without putting simctl on the first-frame path.
        await stream(id)
        guard !Task.isCancelled else { return }
        // Until the controls connect, or on older runtimes, simctl screenshots.
        let list = (try? await SimulatorBridge.devices()) ?? []
        guard !Task.isCancelled else { return }
        devices = list
        let booted = list.filter { $0.state == "Booted" }
        let match = booted.first { $0.id == selected }
        let candidate = match ?? (target == nil && booted.count == 1 ? booted.first : nil)
        if let candidate, id != nil, candidate.id != id { start(candidate.id); return }
        selected = candidate?.id ?? (compact ? nil : list.first { $0.id == id }?.id ?? (booted.isEmpty ? list.first?.id : nil))
        refreshList()
        guard let candidate else { image = nil; loading = false; return }
        var next = ContinuousClock.now
        while !Task.isCancelled {
            if ContinuousClock.now >= next {
                await stream(candidate.id)
                guard !Task.isCancelled else { return }
                next = .now + .seconds(isConnecting ? 2 : 15)
            }
            do {
                let data = try await SimulatorBridge.screenshot(candidate.id)
                guard !Task.isCancelled else { return }
                loading = false
                problem = nil
                image = NSImage(data: data)
                try await Task.sleep(for: .milliseconds(compact ? 1500 : 550))
            } catch {
                guard !Task.isCancelled else { return }
                loading = false
                // The screen is not readable either while iOS starts.
                if !isConnecting {
                    image = nil
                    problem = String(localized: "Could not read the simulator screen.")
                }
                try? await Task.sleep(for: .seconds(isConnecting ? 1 : 4))
            }
        }
    }

    /// Shows the live screen, with controls, for as long as the helper runs.
    private func stream(_ id: String?) async {
        attempts += 1
        let initialMode = compact
        guard let child = try? await SimulatorBridge.Connection(id, compact: initialMode) else { return }
        var first = true
        for await frame in child.frames() {
            guard !Task.isCancelled, id == nil || id == frame.device.id else { return }
            if first {
                first = false
                attempts = 0
                problem = nil
                selected = frame.device.id
                UserDefaults.standard.set(frame.device.id, forKey: deviceKey)
                if device?.state != "Booted" { devices = [frame.device] }
                connection = child
                if initialMode != compact { child.send(compact ? "compact" : "full") }
                refreshList()
            }
            rotation = frame.rotation
            image = NSImage(cgImage: frame.image, size: .zero)
            loading = false
        }
        if !Task.isCancelled { connection = nil }
    }
}
#endif
