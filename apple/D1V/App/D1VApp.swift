import SwiftUI
#if os(macOS)
import CoreSpotlight
#endif

@main
struct D1VApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #else
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @AppStorage(SystemIntegrationSettings.showMenuBarExtra) private var showMenuBarExtra = true
    #endif
    @State private var environment: AppEnvironment

    init() {
        let environment = AppEnvironment.make()
        _environment = State(initialValue: environment)
        #if os(macOS)
        // Menu bar extra, Dock, notifications, Spotlight and intents of the local workbench
        // (does nothing in builds without it).
        SystemIntegrationCenter.shared.attach(environment)
        #endif
    }

    var body: some Scene {
        #if os(macOS)
        // One main window: the router and the terminal sessions are app-wide, so a second copy
        // would only mirror the first. File > New (⌘N) creates a project, or a local session in
        // the build with the local workbench.
        Window(Text(verbatim: "D1V"), id: "main") {
            RootView()
                .modifier(ReleasePresentation())
                .appEnvironment(environment)
                .frame(minWidth: 820, minHeight: 540)
                // Spotlight results for local sessions.
                .onContinueUserActivity(CSSearchableItemActionType) { activity in
                    SystemIntegrationCenter.shared.continueActivity(activity)
                }
                // Folders dropped on the Dock icon or opened with "Open With" start a local session.
                // SwiftUI hands file URLs to `onOpenURL` (the app delegate gets none); RootView's
                // handler still sees every URL, and ignores file URLs.
                .onOpenURL { url in
                    SystemIntegrationCenter.shared.open(url: url)
                }
        }
        .defaultSize(width: 1180, height: 760)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified)
        .commands {
            commands
            CommandGroup(after: .appInfo) {
                Button("What’s New") { NotificationCenter.default.post(name: .showReleaseTour, object: nil) }
            }
        }

        WorkbenchScenes(environment: environment)

        Settings {
            SettingsWindowContent()
                .appEnvironment(environment)
        }

        #if DIRECT_DISTRIBUTION
        // Running background tasks of every session, from the menu bar. Only the direct build has
        // the local workbench; removing the item from the menu bar (⌘-drag) turns the setting off.
        MenuBarExtra(isInserted: menuBarExtraInserted) {
            BackgroundTasksMenuBarContent(center: .shared)
                .appEnvironment(environment)
        } label: {
            BackgroundTasksMenuBarLabel(center: .shared)
        }
        .menuBarExtraStyle(.window)
        #endif
        #else
        WindowGroup {
            RootView()
                .appEnvironment(environment)
        }
        .commands { commands }
        #endif
    }

    #if os(macOS)
    /// The menu bar extra reports its visibility back on every update; writing the same value to
    /// the setting again would update the scene again, so only real changes are written.
    private var menuBarExtraInserted: Binding<Bool> {
        Binding(get: { showMenuBarExtra }, set: { if $0 != showMenuBarExtra { showMenuBarExtra = $0 } })
    }
    #endif

    private var commands: AppCommands {
        let session = environment.auth.isSignedIn && environment.router.selection == .terminal ? environment.terminal.selected : nil
        return AppCommands(environment: environment, isSignedIn: environment.auth.isSignedIn,
                           canUseCloud: environment.auth.isSignedIn && environment.connectivity.isOnline,
                           canUseLocalWorkbench: environment.canUseLocalWorkbench,
                           hasOpenProject: environment.router.hasOpenProject, selection: environment.router.selection,
                           terminalSession: session, terminalAcceptsInput: session?.acceptsInput ?? false,
                           terminalFontSize: environment.terminal.fontSize,
                           localSession: localSession)
    }

    /// The local session on screen, for the Session menu.
    private var localSession: LocalSessionSummary? {
        #if os(macOS)
        guard LocalWorkbench.isAvailable, environment.canUseLocalWorkbench, environment.router.selection == .workbench,
              let selected = environment.localAgent.selectedSession else { return nil }
        return LocalSessionSummary(id: selected.id, isRunning: selected.state == .running)
        #else
        return nil
        #endif
    }
}
