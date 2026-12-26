#if os(macOS)
import AppKit
import SwiftUI

/// The Android tab: the screen of an emulator, live and touchable, or what is still needed to
/// have one.
struct AndroidEmulatorPanel: View {
    let sessionID: LocalSessionID
    @State var feed = AndroidEmulatorFeed()
    @State private var zoom = 1.0
    @State private var stopping = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if feed.loading {
                ProgressView().controlSize(.small)
            } else if feed.needsSetup {
                AndroidSetupView(feed: feed)
            } else {
                VStack(spacing: 10) {
                    header
                    Divider()
                    screen
                }
                .padding(.vertical, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: phase, initial: true) { _, next in
            if next == .background { feed.detach() } else { feed.attach(sessionID) }
        }
        .onAppear { if phase != .background { feed.attach(sessionID) } }
        .onDisappear { feed.detach() }
        .onChange(of: feed.selected) { zoom = 1 }
    }

    private var header: some View {
        HStack {
            Menu {
                ForEach(feed.devices) { device in
                    Button { feed.choose(device.name) } label: {
                        Label { Text(verbatim: device.title) } icon: { Image(systemName: device.running == nil ? "circle" : "circle.fill") }
                    }
                }
                if feed.device?.running != nil, feed.sdk != nil {
                    Divider()
                    Button("Shut Down Device", systemImage: "power") { stopping = true }
                }
            } label: {
                Text(verbatim: feed.device?.title ?? String(localized: "Android Emulator")).lineLimit(1)
            }
            Button("Zoom Out", systemImage: "minus.magnifyingglass") { zoom = max(0.5, zoom - 0.25) }
            Button("Fit", systemImage: "arrow.down.right.and.arrow.up.left") { zoom = 1 }
            Button("Zoom In", systemImage: "plus.magnifyingglass") { zoom = min(3, zoom + 0.25) }
        }
        .labelStyle(.iconOnly).buttonStyle(.borderless).padding(.horizontal, 10)
        .confirmationDialog("Shut down this device?", isPresented: $stopping) {
            Button("Shut Down", role: .destructive) { feed.stop() }
        } message: {
            Text("Apps running on it will close.")
        }
    }

    @ViewBuilder
    private var screen: some View {
        if let image = feed.image, let connection = feed.connection {
            GeometryReader { area in
                let ratio = image.size.width / image.size.height
                let width = max(1, min(area.size.width - 28, (area.size.height - 28) * ratio)) * zoom
                ScrollView([.horizontal, .vertical]) {
                    Image(nsImage: image).resizable()
                        .frame(width: width, height: width / ratio)
                        .overlay { if !feed.booted { starting.background(.regularMaterial) } }
                        .overlay {
                            if feed.booted { AndroidTouchView(connection: connection, rotation: feed.rotation) }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .stroke(.black, lineWidth: 6).allowsHitTesting(false))
                        .accessibilityLabel(Text("Android Emulator"))
                        .padding(12)
                        .frame(minWidth: area.size.width, minHeight: area.size.height)
                }
            }
            HStack(spacing: 18) {
                Button("Back", systemImage: "chevron.backward") { connection.press(.back) }
                Button("Home", systemImage: "circle") { connection.press(.home) }
                Button("Recent Apps", systemImage: "square") { connection.press(.overview) }
                Divider().frame(height: 16)
                Button("Rotate", systemImage: "rotate.right") { connection.turn(landscape: feed.rotation == 0) }
                Button("Copy Screenshot", systemImage: "camera") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([image])
                }
            }
            .labelStyle(.iconOnly).buttonStyle(.plain).font(.title3)
            .padding(.horizontal, 16).padding(.vertical, 9).background(.regularMaterial, in: Capsule())
            .disabled(!feed.booted)
        } else {
            Spacer()
            if feed.device?.running != nil || feed.starting != nil {
                starting
            } else {
                if feed.startFailed {
                    Text("The device did not start. Close other apps to free memory, then try again.")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 24)
                }
                Button("Start Device") { feed.start() }
            }
            Spacer()
        }
    }

    private var starting: some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text("Android is starting…").font(.callout)
            Text("The first start can take a few minutes.").font(.caption).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Sends clicks, drags and typing while they happen, so that lists follow the pointer.
private struct AndroidTouchView: NSViewRepresentable {
    let connection: AndroidConnection
    let rotation: Int

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {
        if view.connection !== connection || view.rotation != rotation { view.lift() }
        view.connection = connection
        view.rotation = rotation
    }
    static func dismantleNSView(_ view: Surface, coordinator: ()) { view.lift() }

    final class Surface: NSView {
        var connection: AndroidConnection?
        var rotation = 0
        /// Where the finger is, while it is down.
        private var finger: CGPoint?
        private var moved = TimeInterval.zero
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        private func point(_ event: NSEvent) -> CGPoint {
            let place = convert(event.locationInWindow, from: nil)
            return CGPoint(x: place.x / max(1, bounds.width), y: place.y / max(1, bounds.height))
        }

        /// A finger left down would block every later touch.
        func lift() {
            guard let finger else { return }
            connection?.touch(finger, rotation: rotation, down: false)
            self.finger = nil
        }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            let place = point(event)
            finger = place
            connection?.touch(place, rotation: rotation, down: true)
        }

        override func mouseDragged(with event: NSEvent) {
            guard finger != nil else { return }
            finger = point(event)
            // Some mice report a thousand times a second.
            guard event.timestamp - moved > 0.008, let finger else { return }
            moved = event.timestamp
            connection?.touch(finger, rotation: rotation, down: true)
        }

        override func mouseUp(with event: NSEvent) {
            guard finger != nil else { return }
            finger = point(event)
            lift()
        }

        override func keyDown(with event: NSEvent) {
            guard event.modifierFlags.isDisjoint(with: [.command, .control]) else { return super.keyDown(with: event) }
            let named: [UInt16: String] = [36: "Enter", 76: "Enter", 48: "Tab", 51: "Backspace", 53: "GoBack",
                                           123: "ArrowLeft", 124: "ArrowRight", 125: "ArrowDown", 126: "ArrowUp"]
            if let key = named[event.keyCode] { connection?.press(key) }
            else if let text = event.characters, !text.isEmpty,
                    text.unicodeScalars.allSatisfy({ $0.value >= 0x20 && !(0xF700...0xF8FF).contains($0.value) }) {
                connection?.type(text)
            }
        }

        @objc func paste(_ sender: Any?) {
            if let text = NSPasteboard.general.string(forType: .string), !text.isEmpty { connection?.paste(text) }
        }
    }
}

/// Opens the tab by itself when the agent puts an app on an Android device: once, and never again
/// after the user has closed it.
struct AndroidEmulatorTrigger: View {
    let sessionID: LocalSessionID
    let transcript: LocalTranscript
    let tabs: InspectorTabs
    let working: Bool

    /// Commands that start an emulator themselves when none runs.
    private static func startsDevice(_ text: String) -> Bool {
        ["run-android", "expo run:android", "expo start --android", "tauri android dev", "cap run android",
         "emulator -avd", "emulator @"].contains { text.contains($0) }
    }

    static func showsApp(_ command: String) -> Bool {
        let text = command.lowercased()
        return startsDevice(text)
            || text.range(of: #"\badb\b[^|;&]*\b(install|install-multiple|am start|monkey)\b"#, options: .regularExpression) != nil
            || text.range(of: #"\bgradlew?\b[^|;&]*\b(\S*:)?(install\w*debug|connected\w*androidtest)\b"#, options: .regularExpression) != nil
            || (text.contains("flutter run") && (text.contains("android") || text.contains("emulator-")))
    }

    /// Whether D1V has to start a device for the command to find one.
    static func needsDevice(_ command: String) -> Bool { showsApp(command) && !startsDevice(command.lowercased()) }

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .onChange(of: transcript.items.last?.seq, initial: true) { _, _ in
                guard working, !tabs.dismissedAndroid, !tabs.tabs.contains(.android), !tabs.minimized.contains(.android) else { return }
                let command = transcript.items.suffix(20).reversed().lazy.compactMap { item -> String? in
                    guard case .tool(let call) = item.kind, let text = call.arguments["command"]?.stringValue,
                          Self.showsApp(text) else { return nil }
                    return text
                }.first
                guard let command else { return }
                Task { await open(for: command) }
            }
    }

    private func open(for command: String) async {
        let (sdk, running) = await Task.detached { (AndroidSDK.locate(), AndroidEmulator.running()) }.value
        // The command means the phone that is plugged in.
        if running.isEmpty, let sdk, await AndroidEmulator.hasPhysicalDevice(sdk) { return }
        let store = InspectorTabStore.shared
        guard !store.tabs(for: sessionID).dismissedAndroid, !store.tabs(for: sessionID).tabs.contains(.android) else { return }
        store.open(.android, in: sessionID)
        if running.isEmpty, Self.needsDevice(command), let sdk, sdk.missing.isEmpty, let name = sdk.devices.first {
            try? AndroidEmulator.start(name, sdk: sdk)
        }
    }
}
#endif
