#if os(macOS)
import SwiftUI

/// What restarts the watching of the browser status: a new connection to the daemon, or Connect.
private struct BrowserWatch: Hashable {
    let connected: Bool
    let attempt: Int
}

/// The transcript's card for the `connect_browser` tool: one button for the step only the user can take.
struct BrowserConnectCard: View {
    let store: LocalAgentStore

    var body: some View {
        let browser = store.browser
        let connected = browser.connected
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: connected.isEmpty ? "globe" : "checkmark.circle.fill")
                    .foregroundStyle(connected.isEmpty ? WorkbenchTheme.secondaryText : WorkbenchTheme.Status.success)
                Group {
                    if connected.isEmpty {
                        Text("Connect your browser")
                    } else {
                        Text("Connected: \(ListFormatter.localizedString(byJoining: connected))")
                    }
                }
                .font(WorkbenchTheme.Fonts.toolTitle)
                .foregroundStyle(WorkbenchTheme.text)
                Spacer(minLength: 8)
                if connected.isEmpty {
                    Button("Connect") { Task { await browser.connect() } }
                        .controlSize(.small)
                        .disabled(browser.isConnecting || !browser.isSupported)
                }
            }
            BrowserConnectNotes(browser: browser)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(WorkbenchTheme.surface))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WorkbenchTheme.divider))
        .frame(maxWidth: 560, alignment: .leading)
        .task(id: BrowserWatch(connected: store.connection.isConnected, attempt: browser.attempt)) { await browser.watch() }
    }
}

/// Settings > Local Workbench: the browsers on this Mac. Empty with a daemon that cannot connect one.
struct BrowserSettingsSection: View {
    let store: LocalAgentStore

    var body: some View {
        let browser = store.browser
        Section {
            if browser.isSupported, let status = browser.status {
                let installed = status.browsers.filter(\.installed)
                ForEach(installed) { item in
                    LabeledContent {
                        if status.isConnected(item) {
                            Text("Connected").foregroundStyle(.secondary)
                        } else {
                            connectButton(item.id)
                        }
                    } label: {
                        Text(verbatim: item.name)
                    }
                }
                if installed.isEmpty {
                    LabeledContent("No supported browser was found on this Mac.") { connectButton(nil) }
                }
                if !status.connected.isEmpty {
                    Text("Connected: \(ListFormatter.localizedString(byJoining: status.connected))")
                        .foregroundStyle(.secondary)
                }
                BrowserConnectNotes(browser: browser)
            }
        } header: {
            if browser.isSupported, browser.status != nil { Text("Browser") }
        } footer: {
            if browser.isSupported, browser.status != nil {
                Text("Several browsers can be connected; a task stays in the browser it started in.")
            }
        }
        .task(id: BrowserWatch(connected: store.connection.isConnected, attempt: browser.attempt)) {
            store.connect(launchDaemon: true)
            await browser.watch()
        }
    }

    private func connectButton(_ id: String?) -> some View {
        Button("Connect") { Task { await store.browser.connect(id) } }
            .disabled(store.browser.isConnecting)
    }
}

/// Under either: how to load the extension by hand, and why a Connect failed.
private struct BrowserConnectNotes: View {
    let browser: LocalBrowserConnection

    var body: some View {
        if browser.showsManualSteps {
            VStack(alignment: .leading, spacing: 4) {
                Text("1. Open your browser's extensions page.")
                Text("2. Turn on Developer mode.")
                Text("3. Click Load unpacked and choose the folder shown in Finder.")
                Button("Show Folder") { browser.showExtensionFolder() }
                    .controlSize(.small)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        if let error = browser.error {
            Text(verbatim: error).font(.callout).foregroundStyle(.red)
        }
    }
}
#endif
