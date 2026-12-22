#if os(macOS)
import AppKit
import SwiftUI

/// The transcript's sign that the agent is using another app: the app, what it is doing right
/// now, and one picture of the window as the first step found it. Deliberately not a live
/// view: the work happens in the background and the picture only says where.
struct ComputerUseCard: View {
    let sessionId: LocalSessionID
    let steps: [LocalStepGroup.Step]
    let isLive: Bool
    @State private var largePicture = false

    private var center: ComputerUseActivityCenter { .shared }

    private var range: (Date, Date) {
        let times = steps.map { Date(timeIntervalSince1970: TimeInterval($0.item.at) / 1000) }
        return (times.min() ?? .now, times.max() ?? .now)
    }

    private var appName: String {
        steps.compactMap { $0.call?.arguments["app"]?.stringValue }.last
            ?? steps.compactMap { $0.call?.arguments["apps"]?.arrayValue?.first?.stringValue }.last ?? ""
    }

    var body: some View {
        let (start, end) = range
        let run = center.run(for: sessionId, from: start, to: isLive ? .distantFuture : end)
        let active = isLive && (run?.isActive ?? true)
        let actionSteps = steps.filter { $0.call?.name == ComputerUseRules.act }.count
        VStack(alignment: .leading, spacing: 10) {
            header(run: run, active: active, actionSteps: actionSteps)
            if let permission = run?.missingPermission, !permission.isGranted {
                PermissionBanner(permission: permission)
            }
            if active, let confirmation = run?.confirmation {
                ConfirmationBanner(confirmation: confirmation)
            }
            if let image = run?.firstShot {
                picture(image, active: active)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(WorkbenchTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(active ? ComputerUseStyle.accent.opacity(0.55) : WorkbenchTheme.divider, lineWidth: active ? 1.5 : 1)
        )
        .frame(maxWidth: 560, alignment: .leading)
        .animation(.easeOut(duration: 0.2), value: active)
    }

    private func header(run: ComputerUseActivityCenter.Run?, active: Bool, actionSteps: Int) -> some View {
        let name = run?.appName ?? appName
        return HStack(alignment: .center, spacing: 10) {
            AppIcon(bundleId: run?.bundleId, name: name)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if run?.isWaiting == true || run?.confirmation != nil, active {
                        Text(verbatim: "✋")
                    } else if active {
                        ComputerUsePulse()
                    }
                    Text(active ? "Using \(name) in the background" : "Used \(name)")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(WorkbenchTheme.text)
                }
                Group {
                    if active, run?.isWaiting == true || run?.confirmation != nil {
                        Text("Waiting for you")
                    } else if active, let label = run?.label, !label.isEmpty {
                        Text(verbatim: label)
                            .contentTransition(.opacity)
                    } else {
                        Text(actionSteps == 1 ? "1 action" : "\(actionSteps) actions")
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(WorkbenchTheme.secondaryText)
                .lineLimit(1)
                .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            if let run, run.pid > 0 {
                Button("Show") { NSRunningApplication(processIdentifier: run.pid)?.activate() }
                    .controlSize(.small)
                    .help("Bring \(name) to the front")
            }
            if active {
                Button {
                    center.stop(sessionId)
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .controlSize(.small)
                .tint(ComputerUseStyle.accent)
                .help("Stop the agent")
            }
        }
    }

    private func picture(_ image: NSImage, active: Bool) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { largePicture.toggle() }
        } label: {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(maxHeight: largePicture ? 420 : 170, alignment: .topLeading)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(WorkbenchTheme.divider))
                .overlay(alignment: .bottomLeading) {
                    Text("First step")
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.regularMaterial, in: Capsule())
                        .padding(6)
                }
                .saturation(active ? 1 : 0.85)
        }
        .buttonStyle(.plain)
        .help(largePicture ? "Smaller" : "Larger")
        .accessibilityLabel(Text("The window when the agent started"))
    }
}

private struct AppIcon: View {
    let bundleId: String?
    let name: String

    var body: some View {
        Group {
            if let icon = Self.icon(bundleId: bundleId, name: name) {
                Image(nsImage: icon).resizable()
            } else {
                Image(systemName: "macwindow").resizable().scaledToFit().padding(5).foregroundStyle(WorkbenchTheme.secondaryText)
            }
        }
        .frame(width: 28, height: 28)
        .accessibilityHidden(true)
    }

    static func icon(bundleId: String?, name: String) -> NSImage? {
        if let bundleId, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        if let running = ComputerUseDriver.running(name),
           let app = NSRunningApplication(processIdentifier: running.pid) {
            return app.icon
        }
        return nil
    }
}

/// A step that sends, deletes or pays, waiting for the user's word.
private struct ConfirmationBanner: View {
    let confirmation: ComputerUseActivityCenter.Confirmation

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "hand.raised")
                .foregroundStyle(ComputerUseStyle.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("Allow this action once?")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(WorkbenchTheme.text)
                Text(verbatim: "\(confirmation.appName) · \(confirmation.action)")
                    .font(.system(size: 12))
                    .foregroundStyle(WorkbenchTheme.secondaryText)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 6)
            ComputerUseConfirmationButtons(confirmation: confirmation)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(ComputerUseStyle.accent.opacity(0.1)))
    }
}

/// A missing macOS permission, with the button that fixes it.
struct PermissionBanner: View {
    let permission: ComputerUsePermission

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.shield")
                .foregroundStyle(WorkbenchTheme.Status.waiting)
            Text(permission == .accessibility
                 ? "D1V needs Accessibility permission to use other apps."
                 : "D1V needs Screen Recording permission to take pictures of windows.")
                .font(.system(size: 12))
                .foregroundStyle(WorkbenchTheme.text)
            Spacer(minLength: 6)
            Button("Open System Settings") { permission.request() }
                .controlSize(.small)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(WorkbenchTheme.Status.waiting.opacity(0.1)))
    }
}
#endif
