#if os(macOS)
import SwiftUI
import AppKit

struct SimulatorPreview: View {
    let sessionID: LocalSessionID
    let transcript: LocalTranscript
    let tabs: InspectorTabs
    var working = false
    private var store: InspectorTabStore { .shared }
    @State private var trigger: UInt64?
    @State private var target: String?


    static func isSimulatorCommand(_ command: String) -> Bool {
        let text = command.lowercased()
        return text.contains("simctl ") || text.contains("ios simulator") ||
            text.contains("iphonesimulator") || startsSimulator(text)
    }

    /// Commands after which a simulator runs without anything more from us.
    private static func startsSimulator(_ text: String) -> Bool {
        ["run-ios", "expo run:ios", "expo start --ios", "tauri ios dev", "cap run ios",
         "open -a simulator", "simctl boot"].contains { text.contains($0) } ||
            (text.contains("flutter run") && (text.contains("iphone") || text.contains("-d ios")))
    }

    /// Whether the command puts an app on a simulator, which is worth showing the panel for;
    /// one that only asks which there are is not.
    static func showsApp(_ command: String) -> Bool {
        let text = command.lowercased()
        guard isSimulatorCommand(text) else { return false }
        return startsSimulator(text) || text.contains("xcodebuild") ||
            ["simctl install", "simctl launch", "simctl openurl", "simctl io "].contains { text.contains($0) }
    }

    /// The simulator to start for `command`, when none runs and the command starts none: the
    /// one it names, else the newest iPhone Pro.
    static func deviceToBoot(_ command: String, devices: [SimulatorBridge.Device]) -> SimulatorBridge.Device? {
        let text = command.lowercased()
        guard showsApp(text), !startsSimulator(text), !devices.contains(where: { $0.state == "Booted" }) else { return nil }
        let phones = devices.filter { $0.name.hasPrefix("iPhone") }
        return targetID(command).flatMap { id in devices.first { $0.id.caseInsensitiveCompare(id) == .orderedSame } }
            ?? devices.first { text.contains("name=\($0.name.lowercased())'") || text.contains("name=\($0.name.lowercased()),") }
            ?? phones.last { $0.name.hasSuffix(" Pro") } ?? phones.last
    }

    static func targetID(_ command: String) -> String? {
        let ids = command.split { !$0.isHexDigit && $0 != "-" }.compactMap { UUID(uuidString: String($0)) }
        return ids.count == 1 ? ids.first?.uuidString : nil
    }

    var body: some View {
        ZStack {
            let manual = tabs.minimized.contains(.simulator)
            if manual || (trigger ?? 0) > (tabs.dismissedSimulator ?? 0) {
                SimulatorPanel(sessionID: sessionID, target: manual ? nil : target,
                               expand: { store.restore(.simulator, in: sessionID, expanded: true) },
                               restore: { store.restore(.simulator, in: sessionID, expanded: false) },
                               close: {
                                   store.dismissSimulator(in: sessionID, through: transcript.items.last?.seq ?? 0)
                                   store.close(.simulator, in: sessionID)
                               }, manual: manual)
                    .id(manual ? nil : target)
            } else {
                Color.clear.frame(width: 0, height: 0)
            }
        }
        .onChange(of: transcript.items.last?.seq, initial: true) { _, _ in
            let last = transcript.items.suffix(80).last { item in
                guard case .tool(let call) = item.kind,
                      let command = call.arguments["command"]?.stringValue else { return false }
                return Self.isSimulatorCommand(command)
            }
            trigger = last?.seq
            if let last, case .tool(let call) = last.kind {
                let command = call.arguments["command"]?.stringValue ?? ""
                target = Self.targetID(command)
                // While the agent works on an iOS app, the side panel opens by itself: once, and
                // never again after the user has closed it.
                if working, tabs.dismissedSimulator == nil, !tabs.tabs.contains(.simulator), Self.showsApp(command) {
                    store.open(.simulator, in: sessionID)
                    Task {
                        guard let devices = try? await SimulatorBridge.devices(),
                              let device = Self.deviceToBoot(command, devices: devices) else { return }
                        _ = try? await SimulatorBridge.run(["simctl", "boot", device.id])
                    }
                }
            }
        }
    }
}

struct SimulatorPanel: View {
    let sessionID: LocalSessionID
    var target: String? = nil
    var expand: (() -> Void)?
    var restore: (() -> Void)?
    var close: (() -> Void)?
    var manual = false
    @Environment(SimulatorFeed.self) private var sharedFeed: SimulatorFeed?
    @State private var localFeed = SimulatorFeed()
    @State private var token = UUID()
    private var feed: SimulatorFeed { sharedFeed ?? localFeed }
    private var compact: Bool { expand != nil }
    private var image: NSImage? { feed.image }
    private var connection: SimulatorBridge.Connection? { feed.connection }
    private var rotation: UInt8 { feed.rotation }
    private var devices: [SimulatorBridge.Device] { feed.devices }
    private var selected: String? { feed.selected }
    private var problem: String? {
        get { feed.problem }
        nonmutating set { feed.problem = newValue }
    }
    @State private var hovering = false
    @State private var zoom = 1.0
    @State private var busy = false
    @Environment(\.scenePhase) private var phase

    private var device: SimulatorBridge.Device? { devices.first { $0.id == selected } }
    private var active: String? { device?.state == "Booted" && phase != .background ? selected : nil }

    var body: some View {
        ZStack {
            if feed.owner != sessionID {
                if !compact || manual { ProgressView().controlSize(.small) }
            } else if compact {
                if let image {
                    VStack(spacing: 5) {
                        PreviewBar(title: device?.name ?? "iOS", symbol: "iphone",
                                   expand: { expand?() }, restore: { restore?() }, close: { close?() })
                            .opacity(hovering ? 1 : 0)
                            .allowsHitTesting(hovering)
                        Button { restore?() } label: {
                            phone(image).frame(maxWidth: 116, maxHeight: 224)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("iOS Simulator"))
                    }
                    .frame(width: 172).padding(8)
                    .background { if hovering { RoundedRectangle(cornerRadius: 14).fill(.regularMaterial) } }
                    .shadow(color: .black.opacity(0.16), radius: 5, y: 2)
                    .onHover { hovering = $0 }
                } else if manual || feed.loading {
                    HStack {
                        if feed.loading { ProgressView().controlSize(.small) }
                        PreviewBar(title: "iOS", symbol: "iphone", expand: { expand?() },
                               restore: { restore?() }, close: { close?() })
                        }
                    .frame(width: 172).padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                } else {
                    Color.clear.frame(width: 0, height: 0)
                }
            } else {
                inspector
            }
        }
        .onChange(of: phase, initial: true) { _, next in
            if next == .background { feed.detach(token, background: true) }
            else { feed.attach(token, session: sessionID, target: target, compact: compact) }
        }
        // A panel that opens by itself can be told it disappeared while it is being placed.
        .onAppear {
            if phase != .background { feed.attach(token, session: sessionID, target: target, compact: compact) }
        }
        .onDisappear { feed.detach(token) }
        .onChange(of: selected) { zoom = 1 }
    }

    private var inspector: some View {
        VStack(spacing: 10) {
            HStack {
                Menu {
                    ForEach(devices) { entry in
                        Button {
                            feed.choose(entry.id)
                        } label: {
                            Label(entry.name + " · " + entry.id.prefix(6), systemImage: entry.state == "Booted" ? "circle.fill" : "circle")
                        }
                    }
                } label: {
                    Text(verbatim: device?.name ?? String(localized: "iOS Simulator")).lineLimit(1)
                }
                .disabled(devices.isEmpty || busy)
                Button("Zoom Out", systemImage: "minus.magnifyingglass") { zoom = max(0.5, zoom - 0.25) }
                Button("Fit", systemImage: "arrow.down.right.and.arrow.up.left") { zoom = 1 }
                Button("Zoom In", systemImage: "plus.magnifyingglass") { zoom = min(3, zoom + 0.25) }
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless).padding(.horizontal, 10)
            Divider()
            if let image, let id = active {
                GeometryReader { area in
                    let ratio = image.size.width / image.size.height
                    let width = max(1, min(area.size.width - 28, (area.size.height - 28) * ratio)) * zoom
                    ScrollView([.horizontal, .vertical]) {
                        phone(image)
                            .frame(width: width, height: width / ratio)
                            .contentShape(Rectangle())
                            .overlay {
                                if let connection {
                                    SimulatorTouchView(connection: connection, rotation: rotation)
                                        .id(id)
                                }
                            }
                            .padding(12)
                            .frame(minWidth: area.size.width, minHeight: area.size.height)
                    }
                }
                HStack(spacing: 18) {
                    Button("Home", systemImage: "house") { connection?.send("home \(rotation)") }
                        .disabled(connection == nil)
                    Button("Rotate", systemImage: "rotate.right") { connection?.send("rotate \(rotation)") }
                        .disabled(connection == nil)
                    Button("Copy Screenshot", systemImage: "camera") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.writeObjects([image])
                    }
                    Button("Open Simulator", systemImage: "arrow.up.forward.app") { openSimulator() }
                }
                .labelStyle(.iconOnly).buttonStyle(.plain).font(.title3)
                .padding(.horizontal, 16).padding(.vertical, 9).background(.regularMaterial, in: Capsule())
                .disabled(busy)
            } else {
                Spacer()
                if feed.loading {
                    ProgressView().controlSize(.small)
                    Text("iOS Simulator").font(.caption).foregroundStyle(.secondary)
                } else if let device, device.state == "Shutdown" {
                    Button("Start Simulator") {
                        perform {
                            _ = try await SimulatorBridge.run(["simctl", "boot", device.id])
                            await feed.discover()
                        }
                    }.disabled(busy)
                } else if devices.isEmpty {
                    Text("No iOS simulator available. Check Xcode and its runtimes.").multilineTextAlignment(.center)
                    Button("Open Simulator") { openSimulator() }
                } else if selected == nil {
                    Text("Choose a simulator").foregroundStyle(.secondary)
                } else if problem == nil { ProgressView().controlSize(.small) }
                Spacer()
            }
            if image != nil && connection == nil {
                if feed.isConnecting {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Connecting simulator controls…").font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("Preview only. Simulator controls unavailable.").font(.caption).foregroundStyle(.secondary)
                    Button("Retry") { feed.retry() }
                }
            }
            if let problem {
                Text(verbatim: problem).font(.caption).foregroundStyle(.secondary)
                Button("Retry") { self.problem = nil; feed.retry() }
            }
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func phone(_ image: NSImage) -> some View {
        Image(nsImage: image).resizable().scaledToFit()
            .clipShape(RoundedRectangle(cornerRadius: compact ? 13 : 30, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: compact ? 13 : 30, style: .continuous)
                .stroke(.black, lineWidth: compact ? 3 : 7))
            .accessibilityLabel(Text("iOS Simulator"))
    }

    private func openSimulator() {
        perform {
            let path = try await SimulatorBridge.run(["--show-sdk-platform-path", "--sdk", "iphonesimulator"])
            let platform = URL(fileURLWithPath: String(decoding: path, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
            let developer = platform.deletingLastPathComponent().deletingLastPathComponent()
            let legacy = developer.appendingPathComponent("Applications/Simulator.app")
            let hub = developer.deletingLastPathComponent().appendingPathComponent("Applications/DeviceHub.app")
            _ = try await NSWorkspace.shared.openApplication(at: FileManager.default.fileExists(atPath: legacy.path) ? legacy : hub, configuration: .init())
        }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        problem = nil
        Task { @MainActor in
            defer { busy = false }
            do { try await action() }
            catch { problem = String(localized: "Simulator action failed. Check Xcode.") }
        }
    }

}

// Take first clicks even when the workbench is inactive. NSScrollView retains
// wheel/trackpad scrolling while a mouse drag belongs to the simulated screen.
private struct SimulatorTouchView: NSViewRepresentable {
    let connection: SimulatorBridge.Connection
    let rotation: UInt8

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {
        if view.connection !== connection || view.rotation != rotation { view.start = nil }
        view.connection = connection
        view.rotation = rotation
    }

    final class Surface: NSView {
        weak var connection: SimulatorBridge.Connection?
        var rotation: UInt8 = 0
        var start: CGPoint?
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            start = convert(event.locationInWindow, from: nil)
        }

        override func mouseDragged(with event: NSEvent) {}

        override func mouseUp(with event: NSEvent) {
            defer { start = nil }
            guard let start, bounds.width > 0, bounds.height > 0 else { return }
            let end = convert(event.locationInWindow, from: nil)
            func point(_ p: CGPoint) -> CGPoint {
                CGPoint(x: p.x / bounds.width, y: p.y / bounds.height)
            }
            connection?.send(SimulatorBridge.gesture(from: point(start), to: point(end),
                swipe: hypot(end.x - start.x, end.y - start.y) > 5, rotation: rotation))
        }
    }
}
#endif
