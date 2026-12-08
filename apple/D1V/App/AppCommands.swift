import SwiftUI

/// Menu bar on the Mac; the same commands are the hardware-keyboard shortcuts on iPad.
///
/// State is passed in from `D1VApp.body` so the menus update when it changes.
struct AppCommands: Commands {
    let environment: AppEnvironment
    let isSignedIn: Bool
    let hasOpenProject: Bool
    let selection: AppRoute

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
            ForEach(ProjectMenuSection.allCases) { section in
                Button(section.title) { environment.router.showProjectSection(section) }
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

        CommandGroup(replacing: .help) {
            Button("D1V Help & Docs") { HelpLinks.openDocs(router: environment.router) }
                .keyboardShortcut("?", modifiers: .command)
            Link("Send Feedback…", destination: HelpLinks.feedback)
        }
    }
}
