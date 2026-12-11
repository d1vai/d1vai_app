#if os(macOS)
import SwiftUI

/// The value of a session's own window (`WindowGroup(for:)`). A struct rather than a bare
/// session id string, so it cannot be confused with another window group's value.
public struct LocalSessionWindowID: Codable, Hashable, Sendable {
    public var sessionId: LocalSessionID

    public init(sessionId: LocalSessionID) {
        self.sessionId = sessionId
    }
}

/// One local session in its own window ("Open in New Window"): the same transcript, composer and
/// inspector as the main window's detail, without the sidebar. Does not change the main window's
/// selection.
public struct WorkbenchSessionWindow: View {
    let sessionId: LocalSessionID?
    @Environment(AppEnvironment.self) private var environment

    public init(sessionId: LocalSessionID?) {
        self.sessionId = sessionId
    }

    public var body: some View {
        content
            .frame(minWidth: 720, minHeight: 480)
            .sceneBackdrop(slot: .workbench)
    }

    @ViewBuilder
    private var content: some View {
        if LocalWorkbench.isAvailable, environment.auth.isSignedIn, let sessionId {
            let store = environment.localAgent
            Group {
                if let session = store.session(sessionId) {
                    WorkbenchSessionDetail(store: store, session: session)
                        .navigationTitle(Text(verbatim: "\(SessionSidebarModel.emoji(session)) \(session.title)"))
                        .navigationSubtitle(Text(verbatim: (session.folder as NSString).abbreviatingWithTildeInPath))
                } else if store.connection.isConnected {
                    ContentUnavailableView("Session Not Found", systemImage: "questionmark.bubble",
                                           description: Text("It may have been archived."))
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .task(id: sessionId) {
                store.connect(launchDaemon: true)
                store.open(sessionId)
            }
        } else {
            ContentUnavailableView("Session Unavailable", systemImage: "laptopcomputer.slash",
                                   description: Text("Sign in to D1V on this Mac to see local sessions."))
        }
    }
}

/// The scenes the local workbench adds to the app: one window per session opened with
/// "Open in New Window". Listed in `D1VApp.body` on macOS.
public struct WorkbenchScenes: Scene {
    let environment: AppEnvironment

    public init(environment: AppEnvironment) {
        self.environment = environment
    }

    public var body: some Scene {
        WindowGroup(Text("Session"), id: "local-session", for: LocalSessionWindowID.self) { $value in
            WorkbenchSessionWindow(sessionId: value?.sessionId)
                .appEnvironment(environment)
        }
        .defaultSize(width: 1000, height: 720)
    }
}
#endif
