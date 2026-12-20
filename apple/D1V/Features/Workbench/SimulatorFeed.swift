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
    var problem: String?

    @ObservationIgnored private var presenter: UUID?
    @ObservationIgnored private var compact = false
    @ObservationIgnored private var target: String?
    @ObservationIgnored private var capture: Task<Void, Never>?
    @ObservationIgnored private var refresh: Task<Void, Never>?
    @ObservationIgnored private var release: Task<Void, Never>?
    private var deviceKey: String { "simulator.device." + (owner ?? "") }
    var device: SimulatorBridge.Device? { devices.first { $0.id == selected } }

    func attach(_ token: UUID, session: LocalSessionID, target: String?, compact: Bool) {
        release?.cancel()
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
        guard presenter == token else { return }
        if background { stop(); return }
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
        let initialMode = compact
        if let child = try? await SimulatorBridge.Connection(id, compact: initialMode) {
            var first = true
            for await frame in child.frames() {
                guard !Task.isCancelled, id == nil || id == frame.device.id else { return }
                if first {
                    first = false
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
        }
        guard !Task.isCancelled else { return }
        connection = nil
        // Older runtimes may only support simctl screenshots.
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
        while !Task.isCancelled {
            do {
                let data = try await SimulatorBridge.screenshot(candidate.id)
                guard !Task.isCancelled else { return }
                loading = false
                problem = nil
                image = NSImage(data: data)
                try await Task.sleep(for: .milliseconds(compact ? 1500 : 550))
            } catch {
                guard !Task.isCancelled else { return }
                image = nil
                loading = false
                problem = String(localized: "Could not read the simulator screen.")
                if !compact { return }
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }
}
#endif
