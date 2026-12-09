import SwiftUI

/// Menu bar on the Mac; the same commands are the hardware-keyboard shortcuts on iPad.
///
/// State is passed in from `D1VApp.body` so the menus update when it changes.
struct AppCommands: Commands {
    let environment: AppEnvironment
    let isSignedIn: Bool
    let hasOpenProject: Bool
    let selection: AppRoute

    /// The session on screen, when the Terminal screen is showing one.
    let terminalSession: TerminalSession?
    let terminalAcceptsInput: Bool
    let terminalFontSize: CGFloat

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Project") { environment.startNewProject() }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(!isSignedIn)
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
            .disabled(!isSignedIn)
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
                .disabled(!isSignedIn)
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
            .disabled(!isSignedIn)
        }

        // Shortcuts on the items of a toolbar menu only work after that menu has been opened once,
        // so the terminal's commands live in the menu bar.
        CommandMenu("Terminal") {
            Button("New Workspace Session") {
                environment.router.open(.terminal)
                environment.terminal.open(.workspace)
            }
            .keyboardShortcut("t", modifiers: .command)
            .disabled(!isSignedIn)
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
