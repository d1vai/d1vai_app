import SwiftUI

/// The local-workbench session on screen, as far as the menus need it.
struct LocalSessionSummary: Equatable {
    var id: String
    var isRunning: Bool
}

/// Menu bar on the Mac; the same commands are the hardware-keyboard shortcuts on iPad.
///
/// State is passed in from `D1VApp.body` so the menus update when it changes.
struct AppCommands: Commands {
    #if os(macOS)
    @FocusedValue(\.inspectorSession) private var inspectorSession
    #endif
    let environment: AppEnvironment
    let isSignedIn: Bool
    /// Signed in and online: the cloud commands work.
    let canUseCloud: Bool
    /// Signed in, or the local workbench used without an account.
    let canUseLocalWorkbench: Bool
    let hasOpenProject: Bool
    let selection: AppRoute

    /// The session on screen, when the Terminal screen is showing one.
    let terminalSession: TerminalSession?
    let terminalAcceptsInput: Bool
    let terminalFontSize: CGFloat
    /// The local session shown in the workbench (direct macOS build only).
    var localSession: LocalSessionSummary?

    /// True in the build with the local workbench: ⌘N starts a local session there.
    private var hasWorkbench: Bool {
        #if os(macOS)
        LocalWorkbench.isAvailable
        #else
        false
        #endif
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            #if os(macOS)
            if hasWorkbench {
                Button("New Session…") { SystemIntegrationCenter.shared.newSession() }
                    .keyboardShortcut("n", modifiers: .command)
                    .disabled(!canUseLocalWorkbench)
            }
            #endif
            Button("New Project") { environment.startNewProject() }
                .keyboardShortcut("n", modifiers: hasWorkbench ? [.command, .shift] : .command)
                .disabled(!canUseCloud)
            #if os(macOS)
            Button("Open Folder…") { environment.router.shellSheet = .openFolder }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(!isSignedIn)
            #endif
            Divider()
            Button("Refresh") {
                Task { await environment.refreshAll() }
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(!canUseCloud)
        }

        #if os(macOS)
        SidebarCommands()
        #endif

        CommandMenu("Go") {
            ForEach(Array(AppRoute.sidebar.enumerated()), id: \.element) { index, route in
                Button {
                    environment.router.open(route)
                } label: {
                    Label(route.title, systemImage: route.systemImage)
                }
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                .disabled(route.requiresCloud ? !canUseCloud : !canUseLocalWorkbench)
            }
        }

        CommandMenu("Project") {
            ForEach(Array(ProjectMenuSection.allCases.enumerated()), id: \.element) { index, section in
                Button(section.title) { environment.router.showProjectSection(section) }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command, .option])
                    .disabled(!hasOpenProject)
            }
            Divider()
            Button("Show All Projects") {
                environment.router.open(.projects)
                environment.router.projectsPath = NavigationPath()
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .disabled(!canUseCloud)
        }

        #if os(macOS)
        if hasWorkbench {
            CommandMenu("Session") {
                Button("Local Workbench") { SystemIntegrationCenter.shared.openWorkbench() }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
                    .disabled(!canUseLocalWorkbench)
                Button("Background Tasks") { SystemIntegrationCenter.shared.showBackgroundTasks() }
                    .keyboardShortcut("b", modifiers: [.command, .shift])
                    .disabled(!canUseLocalWorkbench)
                Divider()
                Button("Close Side Panel Tab") {
                    guard let id = inspectorSession else { return }
                    InspectorTabStore.shared.closeVisibleTab(in: id, store: environment.localAgent)
                }
                .disabled(inspectorSession == nil)
                Button("Interrupt Session") {
                    if let localSession { environment.localAgent.interrupt(localSession.id) }
                }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(localSession?.isRunning != true)
                Button("Stop All Background Tasks of This Session") {
                    if let localSession { SystemIntegrationCenter.shared.stopAllTasks(of: localSession.id) }
                }
                .keyboardShortcut(".", modifiers: [.command, .shift])
                .disabled(localSession == nil)
                Divider()
                // ⌘⇧P is Show All Projects; ⇧⇥ also cycles while typing in a composer.
                Button("Cycle Permission Mode") { NewSessionCenter.shared.cyclePermission(store: environment.localAgent) }
                    .keyboardShortcut("p", modifiers: [.command, .option])
                    .disabled(!canUseLocalWorkbench || selection != .workbench)
            }
        }
        #endif

        // Shortcuts on the items of a toolbar menu only work after that menu has been opened once,
        // so the terminal's commands live in the menu bar.
        CommandMenu("Terminal") {
            Button("New Workspace Session") {
                environment.router.open(.terminal)
                environment.terminal.open(.workspace)
            }
            .keyboardShortcut("t", modifiers: .command)
            .disabled(!canUseCloud)
            Divider()
            Button("Clear") { terminalSession?.clear() }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(terminalSession == nil)
            Button("Send Ctrl-C") { terminalSession?.interrupt() }
                .disabled(!terminalAcceptsInput)
            Divider()
            Button("Bigger Text") { environment.terminal.adjustFontSize(by: 1) }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(terminalSession == nil || terminalFontSize >= TerminalStore.fontSizeRange.upperBound)
            Button("Smaller Text") { environment.terminal.adjustFontSize(by: -1) }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(terminalSession == nil || terminalFontSize <= TerminalStore.fontSizeRange.lowerBound)
            Button("Default Text Size") { environment.terminal.resetFontSize() }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(terminalSession == nil)
        }

        CommandGroup(replacing: .help) {
            Button("D1V Help & Docs") { HelpLinks.openDocs(router: environment.router) }
                .keyboardShortcut("?", modifiers: .command)
            Link("Send Feedback…", destination: HelpLinks.feedback)
        }
    }
}
