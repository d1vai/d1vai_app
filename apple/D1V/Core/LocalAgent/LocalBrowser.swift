#if os(macOS)
import AppKit
#endif
import Foundation
import Observation

/// `chrome.status` and `chrome.connect`: the browsers the daemon can drive through the D1V extension.
public struct LocalBrowserStatus: Codable, Equatable, Sendable {
    public struct Browser: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var installed: Bool
        /// The daemon has registered its native messaging host with this browser.
        public var registered: Bool
    }

    public var browsers: [Browser]
    /// Names of the browsers whose extension is connected now; a second profile reads "Google Chrome 2".
    public var connected: [String]
    public var storeURL: String?
    /// The unpacked extension, for when there is no store listing.
    public var extensionPath: String?

    enum CodingKeys: String, CodingKey {
        case browsers, connected
        case storeURL = "store_url"
        case extensionPath = "extension_path"
    }

    public func isConnected(_ browser: Browser) -> Bool {
        connected.contains { name in
            name == browser.name || (name.hasPrefix(browser.name + " ") && Int(name.dropFirst(browser.name.count + 1)) != nil)
        }
    }

    static let bundleIds: [String: String] = [
        "chrome": "com.google.Chrome", "chrome-beta": "com.google.Chrome.beta", "chrome-dev": "com.google.Chrome.dev",
        "chrome-canary": "com.google.Chrome.canary", "chromium": "org.chromium.Chromium", "edge": "com.microsoft.edgemac",
        "edge-beta": "com.microsoft.edgemac.Beta", "edge-dev": "com.microsoft.edgemac.Dev", "brave": "com.brave.Browser",
        "arc": "company.thebrowser.Browser",
    ]
}

struct LocalBrowserConnectParams: Codable, Sendable {
    var browser: String?

    enum CodingKeys: String, CodingKey { case browser }

    // The daemon expects `"browser": null`, not a missing key.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(browser, forKey: .browser)
    }
}

extension LocalToolCallEntry {
    /// The `connect_browser` tool asks the user to connect a browser: the transcript draws a card.
    public var asksToConnectBrowser: Bool { result?.detail?["connect_browser"] == .bool(true) }
}

#if os(macOS)
/// The browser connection as the transcript card and Settings show it. It is read only while one
/// of them is on screen (`watch`).
@MainActor @Observable
public final class LocalBrowserConnection {
    public private(set) var status: LocalBrowserStatus?
    /// False once the daemon answered `method_not_found` (an older one): nothing is shown, no errors.
    public private(set) var isSupported = true
    /// The extension has to be loaded by hand; set after a Connect without a store listing.
    public private(set) var showsManualSteps = false
    public private(set) var isConnecting = false
    public private(set) var error: String?
    /// Counts Connect presses, so a view that stopped watching starts again.
    public private(set) var attempt = 0
    /// Connections there were at the last Connect, while another is still expected.
    @ObservationIgnored private var awaitingMoreThan: Int?

    @ObservationIgnored private let client: LocalClient
    /// Opens the store page in the browser with this bundle id (the default one when nil).
    @ObservationIgnored private let open: (URL, String?) -> Void
    @ObservationIgnored private let reveal: (URL) -> Void

    init(client: LocalClient, open: @escaping (URL, String?) -> Void = LocalBrowserConnection.openInBrowser,
         reveal: @escaping (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }) {
        self.client = client
        self.open = open
        self.reveal = reveal
    }

    public var connected: [String] { status?.connected ?? [] }

    public func refresh() async {
        do {
            apply(try await client.call("chrome.status", LocalEmpty(), as: LocalBrowserStatus.self))
            isSupported = true
        } catch {
            // A background read: only an older daemon matters.
            if error.isMethodNotFound { isSupported = false }
        }
    }

    /// Reads the status until a browser is connected (and the one asked for, if any). Cancelled
    /// with the view that shows it.
    public func watch(every interval: Duration = .seconds(2)) async {
        while !Task.isCancelled {
            await refresh()
            if !isSupported || (!connected.isEmpty && awaitingMoreThan == nil) { return }
            do { try await Task.sleep(for: interval) } catch { return }
        }
    }

    /// Registers a browser with the daemon, then opens the store page or shows the extension's
    /// folder. Nil picks the default browser, else the first installed one not connected.
    public func connect(_ browserId: String? = nil) async {
        guard !isConnecting else { return }
        isConnecting = true
        defer { isConnecting = false }
        let target = browserId ?? preferredBrowser()
        do {
            let before = connected.count
            let reply = try await client.call("chrome.connect", LocalBrowserConnectParams(browser: target), as: LocalBrowserStatus.self)
            error = nil
            awaitingMoreThan = before
            apply(reply)
            if let url = reply.storeURL.flatMap(URL.init(string:)) {
                open(url, target.flatMap { LocalBrowserStatus.bundleIds[$0] })
            } else if let path = reply.extensionPath {
                showsManualSteps = true
                reveal(URL(fileURLWithPath: path, isDirectory: true))
            }
            attempt += 1
        } catch let failure {
            if failure.isMethodNotFound { isSupported = false } else { error = LocalAgentStore.message(for: failure) }
        }
    }

    public func showExtensionFolder() {
        if let path = status?.extensionPath { reveal(URL(fileURLWithPath: path, isDirectory: true)) }
    }

    private func apply(_ new: LocalBrowserStatus) {
        if status != new { status = new }
        if let before = awaitingMoreThan, new.connected.count > before {
            awaitingMoreThan = nil
            showsManualSteps = false
        }
    }

    private func preferredBrowser() -> String? {
        guard let status else { return nil }
        let candidates = status.browsers.filter { $0.installed && !status.isConnected($0) }
        let usual = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://d1v.ai")!)
            .flatMap { Bundle(url: $0)?.bundleIdentifier }
        return (candidates.first { LocalBrowserStatus.bundleIds[$0.id] == usual } ?? candidates.first)?.id
    }

    private static func openInBrowser(_ url: URL, bundleId: String?) {
        if let bundleId, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }
}
#endif
