#if os(macOS)
import AppKit
import SwiftUI

/// Shown in place of the screen while something is missing: what that is, one button that installs
/// it, and the way to an SDK D1V did not find.
struct AndroidSetupView: View {
    let feed: AndroidEmulatorFeed
    var installer: AndroidInstaller = .shared
    @State private var agreeing: AndroidInstallPlan?
    @State private var wrongFolder = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: "smartphone").font(.system(size: 28)).foregroundStyle(.secondary)
                    Text("Set up the Android Emulator").font(.title3.weight(.semibold))
                    Text("Run and try Android apps right here. You do not need Android Studio.")
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(AndroidComponent.allCases, id: \.self) { part in
                        row(part)
                        if part != AndroidComponent.allCases.last { Divider().padding(.leading, 34) }
                    }
                }
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(WorkbenchTheme.surface))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WorkbenchTheme.divider))
                action
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("Already have the Android SDK?").font(.callout.weight(.medium))
                    Text("D1V uses it instead of downloading another one.").font(.caption).foregroundStyle(.secondary)
                    Button("Choose SDK Folder…", action: chooseFolder).disabled(busy)
                    if wrongFolder {
                        Text("There is no Android SDK in that folder. Choose the one that contains “platform-tools” or “emulator”.")
                            .font(.caption).foregroundStyle(.red)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(20)
            .frame(maxWidth: 440, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .sheet(item: $agreeing) { plan in
            AndroidLicenseSheet(plan: plan) { installer.install() } cancel: { installer.cancel() }
        }
        .onChange(of: installer.phase, initial: true) { _, phase in
            switch phase {
            case .ready(let plan):
                // Nothing to agree to when only the device is missing.
                if plan.licenses.isEmpty { installer.install() } else { agreeing = plan }
            case .done:
                installer.cancel()
                feed.restart(startingDevice: true)
            default: break
            }
        }
    }

    private var busy: Bool {
        switch installer.phase {
        case .idle, .failed, .done: return false
        default: return true
        }
    }

    private func row(_ part: AndroidComponent) -> some View {
        let missing = feed.missing.contains(part)
        return HStack(spacing: 10) {
            Group {
                if missing, active == part { ProgressView().controlSize(.small) }
                else { Image(systemName: missing ? "circle" : "checkmark.circle.fill").foregroundStyle(missing ? Color.secondary : .green) }
            }
            .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: part.title)
                Text(verbatim: part.detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityValue(missing ? Text("Not installed") : Text("Installed"))
    }

    private var active: AndroidComponent? {
        switch installer.phase {
        case .downloading(let part, _, _), .unpacking(let part): return part
        case .creatingDevice: return .device
        default: return nil
        }
    }

    @ViewBuilder
    private var action: some View {
        switch installer.phase {
        case .idle, .done:
            VStack(alignment: .leading, spacing: 6) {
                Button(feed.missing == [.device] ? "Create Device" : "Install") { installer.prepare() }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                if feed.missing.contains(.systemImage) {
                    Text("Downloads about 2.3 GB from Google and needs about 12 GB of free space.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        case .preparing, .ready:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Checking what to download…").foregroundStyle(.secondary)
            }
        case .downloading(_, let received, let total):
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: Double(min(received, total)), total: Double(max(total, 1)))
                HStack {
                    Text("Downloading \(received.formatted(.byteCount(style: .file))) of \(total.formatted(.byteCount(style: .file)))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { installer.cancel() }.controlSize(.small)
                }
                Text("You can close this tab. The download goes on while D1V is open.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .unpacking, .creatingDevice:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Installing…").foregroundStyle(.secondary)
            }
        case .failed(let error):
            VStack(alignment: .leading, spacing: 8) {
                Label { Text(verbatim: error.message) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                Button("Try Again") { installer.prepare() }.buttonStyle(.borderedProminent)
                Link("Install with Android Studio instead", destination: URL(string: "https://developer.android.com/studio")!)
                    .font(.caption)
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.showsHiddenFiles = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard AndroidSDK.locate(in: [url]) != nil else { wrongFolder = true; return }
        wrongFolder = false
        UserDefaults.standard.set(url.path, forKey: AndroidSDK.folderKey)
        feed.restart()
    }
}

/// Google's terms, which the person has to accept before the download.
struct AndroidLicenseSheet: View {
    let plan: AndroidInstallPlan
    let agree: () -> Void
    let cancel: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Android SDK License").font(.headline)
            Text("Google asks you to accept these terms. D1V then downloads \(plan.downloadSize.formatted(.byteCount(style: .file))) into \((plan.root.path as NSString).abbreviatingWithTildeInPath).")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(plan.licenses) { license in
                        Text(verbatim: license.text).font(.system(size: 11)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(10)
            }
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Agree and Install") { agree(); dismiss() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 560, height: 480)
        .interactiveDismissDisabled()
    }
}

extension AndroidInstallPlan: Identifiable {
    var id: String { packages.map(\.path).joined(separator: ",") }
}

private extension AndroidComponent {
    var title: String {
        switch self {
        case .platformTools: return String(localized: "Device tools")
        case .emulator: return String(localized: "Android Emulator")
        case .systemImage: return String(localized: "Android system image")
        case .device: return String(localized: "Virtual device")
        }
    }

    var detail: String {
        switch self {
        case .platformTools: return String(localized: "Installs apps on the device")
        case .emulator: return String(localized: "Runs Android on this Mac")
        case .systemImage: return String(localized: "The Android version that runs")
        case .device: return String(localized: "A phone with its own apps and data")
        }
    }
}

private extension AndroidInstallError {
    var message: String {
        switch self {
        case .offline: return String(localized: "Could not reach Google’s download server. Check your connection or proxy. The download continues where it stopped.")
        case .catalog: return String(localized: "Google’s list of downloads could not be read. Try again later.")
        case .space(let needed, let available):
            return String(localized: "Not enough disk space: \(needed.formatted(.byteCount(style: .file))) needed, \(available.formatted(.byteCount(style: .file))) free.")
        case .checksum: return String(localized: "A download was damaged and has been removed. Try again.")
        case .unpack: return String(localized: "A download could not be unpacked. Try again.")
        case .writing: return String(localized: "D1V could not write to the Android SDK folder. Check its permissions.")
        }
    }
}
#endif
