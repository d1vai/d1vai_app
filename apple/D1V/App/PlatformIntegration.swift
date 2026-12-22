import SwiftUI
#if os(iOS)
import SafariServices
#endif

/// Help and support destinations.
enum HelpLinks {
    static let docs = URL(string: "https://www.d1v.ai/docs")!
    static let feedback = URL(string: "mailto:support@d1v.ai?subject=D1V%20app%20feedback")!

    /// In-app Safari on iOS, the default browser on the Mac.
    @MainActor
    static func openDocs(router: AppRouter) {
        #if os(iOS)
        router.shellSheet = .help
        #else
        NSWorkspace.shared.open(docs)
        #endif
    }
}

/// Actions that reach the app from outside SwiftUI: Home Screen quick actions and the Dock menu.
@MainActor
final class ShellActionCenter {
    enum Action: String {
        case newProject = "ai.d1v.d1vaiapp.new-project"
        case openFolder = "ai.d1v.d1vaiapp.open-folder"
    }

    static let shared = ShellActionCenter()

    private weak var environment: AppEnvironment?
    private var pending: Action?

    func attach(_ environment: AppEnvironment) {
        self.environment = environment
        deliverPending()
    }

    func perform(_ action: Action) {
        pending = action
        deliverPending()
    }

    /// Runs the waiting action once the user is signed in (a quick action can launch the app cold).
    func deliverPending() {
        guard let environment, environment.auth.isSignedIn, let action = pending else { return }
        pending = nil
        switch action {
        case .newProject: environment.startNewProject()
        case .openFolder: environment.router.shellSheet = .openFolder
        }
    }
}

#if os(iOS)
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        application.shortcutItems = [
            UIApplicationShortcutItem(type: ShellActionCenter.Action.newProject.rawValue, localizedTitle: String(localized: "New Project"),
                                      localizedSubtitle: nil, icon: UIApplicationShortcutIcon(systemImageName: "plus"), userInfo: nil),
        ]
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if let item = options.shortcutItem, let action = ShellActionCenter.Action(rawValue: item.type) {
            ShellActionCenter.shared.perform(action)
        }
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

@MainActor
final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem, completionHandler: @escaping (Bool) -> Void) {
        guard let action = ShellActionCenter.Action(rawValue: shortcutItem.type) else {
            completionHandler(false)
            return
        }
        ShellActionCenter.shared.perform(action)
        completionHandler(true)
    }
}

/// In-app browser for help pages.
struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.dismissButtonStyle = .done
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
#else
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let center = SystemIntegrationCenter.shared
        if center.isEnabled {
            // Recent local sessions, then New Session.
            let recent = DockModel.recentSessions(center.snapshot)
            for session in recent {
                let item = NSMenuItem(title: SystemSessionLabel.text(session), action: #selector(openSession(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = session.id
                item.toolTip = session.projectRoot ?? session.cwd
                menu.addItem(item)
            }
            if !recent.isEmpty { menu.addItem(.separator()) }
            let newSession = NSMenuItem(title: String(localized: "New Session…"), action: #selector(newSession), keyEquivalent: "")
            newSession.target = self
            menu.addItem(newSession)
        }
        let newProject = NSMenuItem(title: String(localized: "New Project"), action: #selector(newProject), keyEquivalent: "")
        newProject.target = self
        menu.addItem(newProject)
        let openFolder = NSMenuItem(title: String(localized: "Open Folder…"), action: #selector(openFolder), keyEquivalent: "")
        openFolder.target = self
        menu.addItem(openFolder)
        return menu
    }

    @objc private func openSession(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        SystemIntegrationCenter.shared.openSession(id)
    }

    @objc private func newSession() {
        SystemIntegrationCenter.shared.newSession()
    }

    @objc private func newProject() {
        activate()
        ShellActionCenter.shared.perform(.newProject)
    }

    @objc private func openFolder() {
        activate()
        ShellActionCenter.shared.perform(.openFolder)
    }

    private func activate() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
            window.makeKeyAndOrderFront(nil)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// A click on the Dock icon with no window showing brings the main window back. The app keeps
    /// running with its window closed, and SwiftUI does not reopen a `Window` scene by itself.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !Self.hasMainWindowShowing { Self.openMainWindow() }
        return true
    }

    #if DEBUG
    /// The unit tests run inside the app. They must not disturb whoever is using the Mac: the test
    /// copy never comes to the front, has no Dock icon, and its windows are transparent. They are
    /// still ordered in and laid out, as the tests of real views need.
    func applicationWillFinishLaunching(_ notification: Notification) {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil else { return }
        NSApp.setActivationPolicy(.prohibited)
        for name in [NSWindow.didUpdateNotification, NSWindow.didChangeOcclusionStateNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { note in
                MainActor.assumeIsolated {
                    guard let window = note.object as? NSWindow, window.alphaValue != 0 else { return }
                    window.alphaValue = 0
                    window.ignoresMouseEvents = true
                }
            }
        }
    }
    #endif

    /// Launching must end with the main window on screen, also when it was closed at the last
    /// quit (the closed state is remembered) and the app was not started as a login item.
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            guard NSApp.isActive, !Self.hasMainWindowShowing else { return }
            Self.openMainWindow()
        }
    }

    static var hasMainWindowShowing: Bool {
        NSApp.windows.contains { $0.isVisible && $0.canBecomeMain && !($0 is NSPanel) }
    }

    /// Shows the main window: the one that exists, minimized or hidden, or a new one through the
    /// entry SwiftUI keeps for the `Window` scene in the Window menu.
    static func openMainWindow() {
        if let window = NSApp.windows.first(where: { $0.canBecomeMain && !($0 is NSPanel) && ($0.isVisible || $0.isMiniaturized) }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            return
        }
        guard let item = NSApp.windowsMenu?.items.first(where: { $0.title == "D1V" && $0.action != nil }) else { return }
        NSApp.sendAction(item.action!, to: item.target, from: item)
    }
}

/// Content of the Settings window (⌘,).
struct SettingsWindowContent: View {
    @Environment(AuthStore.self) private var auth
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        Group {
            if auth.isSignedIn || environment.isLocalOnly {
                // No NavigationStack: the Mac settings never push, and a stack lets the content
                // run up under the window's title bar.
                SettingsView()
            } else {
                ContentUnavailableView("Sign In to Change Settings", systemImage: "gearshape")
            }
        }
        .frame(minWidth: 720, idealWidth: 820, minHeight: 480, idealHeight: 580)
    }
}
#endif
