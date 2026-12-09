import SwiftUI

@main
struct D1VApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #else
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif
    @State private var environment = AppEnvironment.make()

    var body: some Scene {
        #if os(macOS)
        // One main window: the router and the terminal sessions are app-wide, so a second copy
        // would only mirror the first. File > New (⌘N) creates a project instead.
        Window(Text(verbatim: "D1V"), id: "main") {
            RootView()
                .appEnvironment(environment)
                .frame(minWidth: 820, minHeight: 540)
        }
        .defaultSize(width: 1180, height: 760)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified)
        .commands { commands }

        Settings {
            SettingsWindowContent()
                .appEnvironment(environment)
        }
        #else
        WindowGroup {
            RootView()
                .appEnvironment(environment)
        }
        .commands { commands }
        #endif
    }

    private var commands: AppCommands {
        let session = environment.auth.isSignedIn && environment.router.selection == .terminal ? environment.terminal.selected : nil
        return AppCommands(environment: environment, isSignedIn: environment.auth.isSignedIn,
                           hasOpenProject: environment.router.hasOpenProject, selection: environment.router.selection,
                           terminalSession: session, terminalAcceptsInput: session?.acceptsInput ?? false,
                           terminalFontSize: environment.terminal.fontSize)
    }
}
