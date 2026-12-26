#if os(macOS)
import AppKit
import SwiftUI

/// A device asking to use this Mac: who, the code to compare and what it may do.
struct CloudComputerRequestSheet: View {
    let request: LocalRemoteRequest
    /// Requests behind this one.
    var waiting = 0
    var error: String?
    let answer: (_ allow: Bool, _ access: LocalRemoteAccess) -> Void
    let close: () -> Void

    @State private var access = LocalRemoteAccess.control
    @State private var confirmsFull = false
    /// Return allows only after a moment, so a key on its way elsewhere cannot let a device in.
    @State private var armed = false

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: CloudComputerDevice.symbol(platform: request.platform, model: request.model))
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(.secondary)
                .frame(height: 44)
                .accessibilityHidden(true)
            Text("“\(request.name)” wants to control this Mac")
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, DS.Spacing.m)
            if !request.model.isEmpty, request.model != request.name {
                Text(verbatim: request.model)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.top, DS.Spacing.xs)
            }

            Text(verbatim: CloudComputerDevice.code(request.code))
                .font(.system(size: 40, weight: .medium, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity)
                .padding(.vertical, DS.Spacing.m)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                .padding(.top, DS.Spacing.l)
                .accessibilityLabel(Text(verbatim: request.code.map(String.init).joined(separator: " ")))
            Text(verbatim: CloudComputerDevice.compare(platform: request.platform, model: request.model))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, DS.Spacing.s)

            Picker("Access", selection: $access) {
                ForEach(LocalRemoteAccess.levels, id: \.self) { level in
                    Text(verbatim: level.title).tag(level)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.top, DS.Spacing.xl)
            Text(verbatim: access.explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.top, DS.Spacing.s)

            if let error {
                Text(verbatim: error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .padding(.top, DS.Spacing.s)
            }

            HStack(spacing: DS.Spacing.m) {
                Button { answer(false, access) } label: {
                    Text("Don’t Allow").frame(maxWidth: .infinity)
                }
                Button {
                    if access == .full { confirmsFull = true } else { answer(true, access) }
                } label: {
                    Text("Allow").frame(maxWidth: .infinity)
                }
                .keyboardShortcut(armed ? .defaultAction : nil)
            }
            .controlSize(.large)
            .padding(.top, DS.Spacing.xl)

            footer
                .font(.caption)
                .foregroundStyle(.tertiary)
                .padding(.top, DS.Spacing.m)
        }
        .padding(DS.Spacing.xl)
        .frame(width: 380)
        .fixedSize(horizontal: false, vertical: true)
        // Escape closes without answering; the account menu keeps showing the request.
        .onExitCommand(perform: close)
        .background {
            Button("Close", action: close)
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .task {
            try? await Task.sleep(for: .seconds(1))
            armed = true
        }
        .alert(Text("Give “\(request.name)” full control?"), isPresented: $confirmsFull) {
            Button("Give Full Control", role: .destructive) { answer(true, .full) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It can run any command on this Mac without asking.")
        }
    }

    private var footer: some View {
        HStack(spacing: DS.Spacing.xs) {
            if request.expiresAt > 0 {
                let end = Date(timeIntervalSince1970: Double(request.expiresAt) / 1_000)
                Text("Expires in \(Text(timerInterval: min(Date(), end)...end, countsDown: true))")
                    .monospacedDigit()
            }
            if waiting > 0 {
                if request.expiresAt > 0 { Text(verbatim: "·") }
                Text("\(waiting) more waiting")
            }
        }
    }
}

/// Puts the request sheet over the main window, above any other sheet that is open.
struct CloudComputerRequestPresentation: ViewModifier {
    @Environment(AppEnvironment.self) private var environment

    func body(content: Content) -> some View {
        content.background {
            if LocalWorkbench.isAvailable, environment.auth.isSignedIn {
                let remote = environment.localAgent.remote
                CloudComputerSheetAnchor(remote: remote, requestId: remote.presentedRequest?.id)
            }
        }
    }
}

struct CloudComputerSheetAnchor: NSViewRepresentable {
    let remote: LocalRemoteControl
    let requestId: String?

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        view.remote = remote
        view.requestId = requestId
        view.setNeedsPresent()
    }

    static func dismantleNSView(_ view: Anchor, coordinator: ()) {
        view.end()
    }

    final class Anchor: NSView {
        var remote: LocalRemoteControl?
        var requestId: String?
        private var sheet: NSWindow?
        private var shownId: String?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            setNeedsPresent()
        }

        /// Sheets must not be begun in the middle of a view update.
        func setNeedsPresent() {
            DispatchQueue.main.async { [weak self] in self?.present() }
        }

        private func present() {
            guard shownId != requestId || (requestId != nil && sheet == nil) else { return }
            end()
            guard let window, let remote, let requestId else { return }
            let host = NSHostingController(rootView: CloudComputerSheetContent(remote: remote, requestId: requestId))
            host.sizingOptions = .preferredContentSize
            let sheet = NSWindow(contentViewController: host)
            sheet.styleMask = [.titled]
            self.sheet = sheet
            shownId = requestId
            window.beginCriticalSheet(sheet)
        }

        func end() {
            if let sheet { sheet.sheetParent?.endSheet(sheet) }
            sheet = nil
            shownId = nil
        }
    }
}

private struct CloudComputerSheetContent: View {
    let remote: LocalRemoteControl
    let requestId: String

    var body: some View {
        if let request = remote.requests.first(where: { $0.id == requestId }) {
            CloudComputerRequestSheet(request: request, waiting: remote.requests.count - 1, error: remote.error) { allow, access in
                Task { await remote.respond(to: request.id, allow: allow, access: access) }
            } close: {
                remote.dismiss(request.id)
            }
        } else {
            Color.clear.frame(width: 380, height: 200)
        }
    }
}
#endif
