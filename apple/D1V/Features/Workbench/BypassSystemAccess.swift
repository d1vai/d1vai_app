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
        case .fullDiskAccess: return Self.hasFullDiskAccess()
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

    private static func open(_ address: String) {
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }
}

/// Offers the system permissions once, the first time Bypass Permissions is put into effect
/// (also for someone who accepted Bypass Permissions before this existed).
@MainActor
final class BypassSystemAccess: NSObject, NSWindowDelegate {
    static let shared = BypassSystemAccess()

    private var observer: NSObjectProtocol?
    private var panel: NSWindow?

    private override init() { super.init() }

    func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: PermissionPresetMemory.bypassChosen, object: nil, queue: .main) { [weak self] _ in
            // The permission alert may still be dismissing when its action posts this.
            // Let the action finish applying the new preset before showing the optional guide.
            DispatchQueue.main.async { self?.offerOnce() }
        }
    }

    /// Whether the offer should be shown: once only, never in a test host, and not when
    /// everything is already granted.
    nonisolated static func shouldOffer(memory: PermissionPresetMemory, isTestHost: Bool, missing: [BypassSystemPermission]) -> Bool {
        guard !isTestHost, !missing.isEmpty else { return false }
        return memory.takeSystemAccessOffer()
    }

    private func offerOnce() {
        let isTestHost = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        let missing = isTestHost ? [] : BypassSystemPermission.allCases.filter { !$0.isGranted }
        guard panel == nil, Self.shouldOffer(memory: PermissionPresetMemory(), isTestHost: isTestHost, missing: missing) else { return }
        present()
    }

    /// System Settings is optional here. A separate window keeps the workbench interactive
    /// even when another alert or sheet is already being dismissed.
    @discardableResult
    func present() -> NSWindow {
        if let panel { return panel }
        let hosting = NSHostingController(rootView: BypassSystemAccessView { [weak self] in self?.panel?.close() })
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
        }
    }
}

/// The two permissions with their state. The state is read again once a second while the panel
/// is open, and when D1V becomes active (the user comes back from System Settings).
struct BypassSystemAccessView: View {
    let onDone: () -> Void

    @State private var granted: [BypassSystemPermission: Bool] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Let Commands Run Without Interruptions")
                    .font(.headline)
                Text("With Bypass Permissions, D1V no longer asks before running a command. macOS still does, unless D1V has these permissions. Turn them on in System Settings.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 0) {
                ForEach(BypassSystemPermission.allCases) { permission in
                    row(permission)
                    if permission != BypassSystemPermission.allCases.last { Divider() }
                }
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            Text("Full Disk Access applies after D1V is reopened.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .task {
            while !Task.isCancelled {
                refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func row(_ permission: BypassSystemPermission) -> some View {
        HStack(spacing: 10) {
            Image(systemName: permission.symbol)
                .font(.title3)
                .frame(width: 26)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(permission.title)
                Text(permission.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if granted[permission] == true {
                Label("Granted", systemImage: "checkmark.circle.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.callout)
                    .foregroundStyle(.green)
            } else {
                Button("Open Settings") { permission.request() }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func refresh() {
        var next: [BypassSystemPermission: Bool] = [:]
        for permission in BypassSystemPermission.allCases { next[permission] = permission.isGranted }
        if next != granted { granted = next }
    }
}
#endif
