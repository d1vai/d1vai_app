#if os(macOS)
import AppKit
import ApplicationServices
import SwiftUI

/// A macOS privacy permission that Bypass Permissions works best with. Commands the agent
/// runs are attributed to D1V, so without these macOS stops them with its own prompts.
enum BypassSystemPermission: String, CaseIterable, Identifiable {
    case accessibility
    case fullDiskAccess

    var id: String { rawValue }

    var title: String {
        switch self {
        case .accessibility: return String(localized: "Accessibility")
        case .fullDiskAccess: return String(localized: "Full Disk Access")
        }
    }

    var detail: String {
        switch self {
        case .accessibility: return String(localized: "Lets commands control apps and windows.")
        case .fullDiskAccess: return String(localized: "Lets commands read and write files anywhere, such as Desktop and Documents.")
        }
    }

    var symbol: String {
        switch self {
        case .accessibility: return "accessibility"
        case .fullDiskAccess: return "internaldrive"
        }
    }

    var isGranted: Bool {
        switch self {
        case .accessibility: return AXIsProcessTrusted()
        case .fullDiskAccess: return Self.seenFullDiskAccess || Self.hasFullDiskAccess()
        }
    }

    /// The switch to turn on, as the guide names it.
    var instruction: LocalizedStringKey {
        switch self {
        case .accessibility: "In System Settings, turn on D1V under Accessibility."
        case .fullDiskAccess: "In System Settings, turn on D1V under Full Disk Access. If macOS offers to quit and reopen D1V, accept: this guide continues."
        }
    }

    /// Shows the system's own prompt where there is one, and opens the right Settings pane.
    func request() {
        switch self {
        case .accessibility:
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            if !AXIsProcessTrustedWithOptions(options) {
                Self.open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
            }
        case .fullDiskAccess:
            // There is no system prompt for it. Probing a protected file lists D1V in the pane.
            _ = Self.hasFullDiskAccess()
            Self.open("x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
        }
    }

    /// Full Disk Access cannot be queried: reading a file only it unlocks is the usual test.
    /// A file that does not exist says nothing, so several are tried.
    static func hasFullDiskAccess(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let probes = ["Library/Application Support/com.apple.TCC/TCC.db", "Library/Safari/CloudTabs.db", "Library/Safari/Bookmarks.plist"]
        for probe in probes {
            let descriptor = Darwin.open(home.appendingPathComponent(probe).path, O_RDONLY)
            if descriptor >= 0 {
                close(descriptor)
                return true
            }
            if errno == EPERM || errno == EACCES { return false }
        }
        return false
    }

    /// macOS can keep answering a running app as before, while the commands it starts already
    /// have the access.
    nonisolated(unsafe) private static var seenFullDiskAccess = false

    /// The permissions still missing. Asks a command too, as that is what needs them.
    @MainActor
    static func missing() async -> Set<BypassSystemPermission> {
        var missing = Set(allCases.filter { !$0.isGranted })
        if missing.contains(.fullDiskAccess), await Task.detached(operation: commandHasFullDiskAccess).value {
            seenFullDiskAccess = true
            missing.remove(.fullDiskAccess)
        }
        return missing
    }

    @Sendable private static func commandHasFullDiskAccess() -> Bool {
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db")
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/usr/bin/head")
        command.arguments = ["-c", "1", file.path]
        command.standardOutput = FileHandle.nullDevice
        command.standardError = FileHandle.nullDevice
        guard (try? command.run()) != nil else { return false }
        command.waitUntilExit()
        return command.terminationStatus == 0
    }

    private static func open(_ address: String) {
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }
}

/// Guides the user through the system permissions whenever Bypass Permissions is chosen or a
/// message is sent with it while one is missing, until they are on or the user asks to stop.
@MainActor
final class BypassSystemAccess: NSObject, NSWindowDelegate {
    static let shared = BypassSystemAccess()

    private var observer: NSObjectProtocol?
    private var panel: NSWindow?
    private var checking = false
    private let memory = PermissionPresetMemory()

    private override init() { super.init() }

    private var isTestHost: Bool { ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil }

    func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: PermissionPresetMemory.bypassChosen, object: nil, queue: .main) { [weak self] _ in
            // The permission alert may still be dismissing when its action posts this.
            // Let the action finish applying the new preset before showing the guide.
            DispatchQueue.main.async { self?.offer() }
        }
        // macOS reopened the app for a permission: go on where the user was, or say it worked.
        if !isTestHost, memory.systemAccessPending { DispatchQueue.main.async { self.present() } }
    }

    /// Whether the guide should be shown: when something is missing, unless the user asked not
    /// to see it again, and never in a test host.
    nonisolated static func shouldOffer(memory: PermissionPresetMemory, isTestHost: Bool, missing: Set<BypassSystemPermission>) -> Bool {
        !isTestHost && !missing.isEmpty && !memory.systemAccessMuted
    }

    /// Shows the guide if a permission is missing. The message being sent does not wait for it.
    func offer() {
        guard !isTestHost, !memory.systemAccessMuted, !checking else { return }
        if let panel { return panel.orderFront(nil) }
        checking = true
        Task {
            let missing = await BypassSystemPermission.missing()
            checking = false
            if panel == nil, Self.shouldOffer(memory: memory, isTestHost: isTestHost, missing: missing) { present() }
        }
    }

    /// System Settings is optional here. A separate window keeps the workbench interactive
    /// even when another alert or sheet is already being dismissed.
    @discardableResult
    func present() -> NSWindow {
        if let panel { return panel }
        let guide = SystemAccessGuide()
        guide.canMute = memory.systemAccessOffered
        guide.onRequest = { [weak self] in
            guard let self, !isTestHost else { return }
            memory.systemAccessPending = true
            // Beside System Settings, not behind it, while the user looks for the switch.
            panel?.level = .floating
        }
        guide.onGranted = { [weak self] in
            NSApp.activate()
            self?.panel?.makeKeyAndOrderFront(nil)
        }
        if !isTestHost { memory.systemAccessOffered = true }
        let hosting = NSHostingController(rootView: BypassSystemAccessView(guide: guide) { [weak self] muted in
            if muted { self?.memory.systemAccessMuted = true }
            self?.panel?.close()
        })
        hosting.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable]
        window.title = String(localized: "System Access")
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        panel = window
        window.makeKeyAndOrderFront(nil)
        return window
    }

    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? NSWindow, panel === window {
            panel = nil
            if !isTestHost { memory.systemAccessPending = false }
        }
    }
}

/// Where the user is in the guide: which permissions are on, and the one to turn on now.
@MainActor
@Observable
final class SystemAccessGuide {
    private(set) var granted: Set<BypassSystemPermission>
    /// Those whose Settings pane was opened, so the guide is waiting for the switch.
    private(set) var requested: Set<BypassSystemPermission>
    /// A step the user picked out of order.
    private var picked: BypassSystemPermission?
    var canMute = false
    @ObservationIgnored var onRequest: () -> Void = {}
    @ObservationIgnored var onGranted: () -> Void = {}

    init(granted: Set<BypassSystemPermission>? = nil, requested: Set<BypassSystemPermission> = []) {
        self.granted = granted ?? Set(BypassSystemPermission.allCases.filter(\.isGranted))
        self.requested = requested
    }

    var isComplete: Bool { granted.count == BypassSystemPermission.allCases.count }

    var current: BypassSystemPermission? {
        if let picked, !granted.contains(picked) { return picked }
        return BypassSystemPermission.allCases.first { !granted.contains($0) }
    }

    func pick(_ permission: BypassSystemPermission) { picked = permission }

    func request(_ permission: BypassSystemPermission) {
        requested.insert(permission)
        onRequest()
        permission.request()
    }

    /// Takes a new reading. Turning one on brings the guide back to the front with the next step.
    func update(missing: Set<BypassSystemPermission>) {
        let now = Set(BypassSystemPermission.allCases).subtracting(missing)
        guard now != granted else { return }
        let new = now.subtracting(granted)
        granted = now
        guard !new.isEmpty else { return }
        picked = nil
        let names = new.map(\.title).joined(separator: ", ")
        AccessibilityNotification.Announcement(String(localized: "\(names) is on")).post()
        if !requested.isDisjoint(with: new) { onGranted() }
    }
}

/// The permissions as steps: one is open at a time with what to do, and it closes with a check
/// mark as soon as macOS reports the switch. Leaving early is possible but is not the main button.
struct BypassSystemAccessView: View {
    let guide: SystemAccessGuide
    /// Polls macOS for changes; tests that draw a state turn it off.
    var watches = true
    /// Closes the guide; true when the user does not want to see it again.
    let onClose: (Bool) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            VStack(spacing: 8) {
                ForEach(Array(BypassSystemPermission.allCases.enumerated()), id: \.element) { index, permission in
                    SystemAccessStep(guide: guide, permission: permission, number: index + 1)
                }
            }
            footer
        }
        .padding(24)
        .frame(width: 460)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: guide.granted)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: guide.current)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: guide.requested)
        .task {
            while watches, !Task.isCancelled {
                guide.update(missing: await BypassSystemPermission.missing())
                if guide.isComplete { return }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: guide.isComplete ? "checkmark.shield.fill" : "lock.shield")
                .font(.system(size: 30))
                .foregroundStyle(guide.isComplete ? Color.green : Color.accentColor)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(guide.isComplete ? "You're All Set" : "Finish Setting Up Bypass Permissions")
                    .font(.title3.weight(.semibold))
                Text(guide.isComplete
                     ? "Commands can now run without macOS stopping them."
                     : "D1V no longer asks before running a command, but macOS still does. Turn on both permissions so commands are not interrupted.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                progress.padding(.top, 7)
            }
        }
    }

    private var progress: some View {
        HStack(spacing: 5) {
            ForEach(BypassSystemPermission.allCases.indices, id: \.self) { index in
                Capsule()
                    .fill(index < guide.granted.count ? AnyShapeStyle(.green) : AnyShapeStyle(.quaternary))
                    .frame(width: 44, height: 4)
            }
            Text("\(guide.granted.count) of \(BypassSystemPermission.allCases.count) on")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
                .padding(.leading, 4)
        }
        .accessibilityElement(children: .combine)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if guide.isComplete {
                Spacer()
                Button { onClose(false) } label: { Text("Done").frame(minWidth: 64) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            } else {
                Text("You will be reminded when you send a message with Bypass Permissions.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if guide.canMute {
                    Button("Don't Remind Me") { onClose(true) }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                Button("Later") { onClose(false) }
                    .keyboardShortcut(.cancelAction)
                    .fixedSize()
            }
        }
        .controlSize(.large)
    }
}

/// One permission: a numbered row, opened up while it is the one to turn on.
private struct SystemAccessStep: View {
    let guide: SystemAccessGuide
    let permission: BypassSystemPermission
    let number: Int

    private var isGranted: Bool { guide.granted.contains(permission) }
    private var isCurrent: Bool { guide.current == permission }
    private var isWaiting: Bool { guide.requested.contains(permission) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                badge
                VStack(alignment: .leading, spacing: 2) {
                    Text(permission.title).fontWeight(.medium)
                    Text(permission.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if isGranted {
                    Text("Granted").font(.callout.weight(.medium)).foregroundStyle(.green)
                }
            }
            if isCurrent { action.padding(.leading, 38).transition(.opacity) }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(isCurrent ? AnyShapeStyle(Color.accentColor.opacity(0.07)) : AnyShapeStyle(.quaternary.opacity(0.4))))
        .overlay(shape.strokeBorder(isCurrent ? Color.accentColor.opacity(0.35) : .clear))
        .contentShape(shape)
        .onTapGesture { if !isGranted { guide.pick(permission) } }
        .accessibilityElement(children: .contain)
    }

    private var badge: some View {
        ZStack {
            Circle().fill(isGranted ? AnyShapeStyle(.green) : isCurrent ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary))
            if isGranted {
                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            } else {
                Text(verbatim: "\(number)").font(.callout.weight(.semibold).monospacedDigit())
                    .foregroundStyle(isCurrent ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
            }
        }
        .frame(width: 26, height: 26)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var action: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(permission.instruction)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            if isWaiting {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for you to turn on D1V…").font(.callout).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Open Settings Again") { guide.request(permission) }
                }
                Divider()
                HStack(spacing: 10) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath))
                        .resizable()
                        .frame(width: 34, height: 34)
                        .onDrag { NSItemProvider(object: Bundle.main.bundleURL as NSURL) }
                        .help(Text("Drag D1V into the list"))
                        .accessibilityLabel(Text("Drag D1V into the list"))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("D1V is not in the list? Drag this icon into it.")
                        if permission == .fullDiskAccess {
                            HStack(spacing: 4) {
                                Text("It is on, but nothing happens here?")
                                Button("Reopen D1V") { AppLanguage.relaunch() }.buttonStyle(.link)
                            }
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            } else {
                Button { guide.request(permission) } label: {
                    Text("Open System Settings").frame(minWidth: 140)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            }
        }
    }
}
#endif
