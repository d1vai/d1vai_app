import Observation
import SwiftUI

/// Top-level destinations. One enum drives the iPhone tab bar and the iPad / Mac sidebar.
public enum AppRoute: String, CaseIterable, Identifiable, Hashable, Sendable {
    case projects, terminal, community, plan, settings, account
    /// The local workbench (direct macOS build only; see `isAvailable`).
    case workbench
    /// The global background-tasks page of the local workbench (direct macOS build only).
    case tasks
    /// The account's computers with Cloud Computer on (iPhone and iPad only).
    case computers

    public var id: String { rawValue }

    /// Tabs on iPhone (and any compact-width window).
    public static var tabs: [AppRoute] {
        #if os(iOS)
        [.projects, .computers, .terminal, .community, .account]
        #else
        [.projects, .terminal, .community, .account]
        #endif
    }
    /// Sidebar rows on iPad and Mac.
    public static var sidebar: [AppRoute] {
        #if os(iOS)
        [.projects, .computers, .terminal, .community, .plan, .settings]
        #else
        [.projects, .terminal, .community, .plan, .settings]
        #endif
    }
    /// Routes of the local workbench, when this build offers it. The main sidebar lists local
    /// sessions (which show `.workbench`) and a row for `.tasks` instead of a row per route.
    public static var localSidebar: [AppRoute] {
        #if os(macOS)
        LocalWorkbench.isAvailable ? [.workbench, .tasks] : []
        #else
        []
        #endif
    }

    /// False for the local-workbench routes in builds that do not offer them.
    public var isAvailable: Bool {
        switch self {
        case .workbench, .tasks: return AppRoute.localSidebar.contains(self)
        case .computers: return AppRoute.tabs.contains(self)
        default: return true
        }
    }

    public var title: LocalizedStringKey {
        switch self {
        case .projects: return "Projects"
        case .terminal: return "Terminal"
        case .community: return "Community"
        case .plan: return "Plan & Usage"
        case .settings: return "Settings"
        case .account: return "Account"
        case .workbench: return "Local Workbench"
        case .tasks: return "Background Tasks"
        case .computers: return "Computers"
        }
    }

    public var systemImage: String {
        switch self {
        case .projects: return "square.stack.3d.up"
        case .terminal: return "terminal"
        case .community: return "person.2"
        case .plan: return "chart.bar.doc.horizontal"
        case .settings: return "gearshape"
        case .account: return "person.crop.circle"
        case .workbench: return "laptopcomputer"
        case .tasks: return "list.bullet.rectangle.portrait"
        case .computers: return "desktopcomputer"
        }
    }

    /// True for screens that need the D1V server (and an account). Offline they are dimmed and
    /// disabled where they are offered; Settings and the local workbench work without it.
    public var requiresCloud: Bool {
        switch self {
        case .projects, .terminal, .community, .plan, .account, .computers: return true
        case .settings, .workbench, .tasks: return false
        }
    }

    /// The screen to show at launch instead of `route` when the cloud is not available: the
    /// local workbench where this build has one, else `route` itself (its saved data is shown).
    public static func launchRoute(_ route: AppRoute, gate: OnlineGate, workbenchAvailable: Bool) -> AppRoute {
        guard route.requiresCloud, gate.isBlocked, workbenchAvailable else { return route }
        return .workbench
    }

    /// The sidebar row that stands in for this route (Account lives under Settings there).
    var sidebarEquivalent: AppRoute { self == .account ? .settings : self }
}

/// A selectable row of the iPad / Mac sidebar: a route, or (direct macOS build) a local session,
/// which shows the workbench with that session.
public enum SidebarItem: Hashable, Sendable {
    case route(AppRoute)
    /// A local session's id (`LocalSessionID`).
    case session(String)
}

/// Navigation state shared by the whole app.
///
/// `open(_:)` works from anywhere. In the sidebar layout it selects the row. In the tab layout it
/// selects the tab, or presents Plan & Usage / Settings as a sheet because they have no tab.
@MainActor
@Observable
public final class AppRouter {
    /// Selected sidebar row (regular width, macOS).
    public var selection: AppRoute = .projects
    /// Selected tab (compact width).
    public var tab: AppRoute = .projects
    /// Route shown as a sheet in the tab layout.
    public var sheet: AppRoute?
    /// Navigation path of the Projects stack. Push a `Project` to open its detail screen.
    public var projectsPath = NavigationPath()

    /// Shell-level sheet (New Project, Open Folder, Help) presented over whatever is on screen.
    public var shellSheet: ShellSheet?
    /// Bumped by File > Refresh (⌘R). Screens observe it with `onChange` and reload their data.
    public private(set) var refreshToken = 0

    public init() {}

    /// Asks the visible screen to reload.
    public func requestRefresh() {
        refreshToken &+= 1
    }

    /// Asks the open project screen to show one of its sections (Project menu on Mac and iPad).
    /// Delivered as `Notification.Name.d1vShowProjectSection` with the section's raw value in `userInfo["section"]`.
    public func showProjectSection(_ section: ProjectMenuSection) {
        NotificationCenter.default.post(name: .d1vShowProjectSection, object: nil, userInfo: ["section": section.rawValue])
    }

    /// True while a project's detail screen is on the Projects stack.
    public var hasOpenProject: Bool {
        selection == .projects && !projectsPath.isEmpty
    }

    public func open(_ route: AppRoute) {
        selection = route.sidebarEquivalent
        if AppRoute.tabs.contains(route) {
            sheet = nil
            tab = route
        } else {
            sheet = route
        }
    }

    /// Opens a project's detail screen from anywhere.
    public func open(_ project: Project) {
        open(.projects)
        projectsPath = NavigationPath([project])
    }

    public func reset() {
        selection = .projects
        tab = .projects
        sheet = nil
        projectsPath = NavigationPath()
    }

    /// Deep links other than the login callback: `d1vai://projects`, `d1vai://plan`, …
    /// Returns false when the URL does not name a route.
    @discardableResult
    public func handle(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == OAuthCallback.scheme,
              let route = AppRoute(rawValue: (url.host ?? "").lowercased()), route.isAvailable else {
            return false
        }
        open(route)
        return true
    }
}

/// Sheets owned by the app shell.
public enum ShellSheet: String, Identifiable, Sendable {
    case newProject, openFolder, help

    public var id: String { rawValue }
}

/// Sections of a project's detail screen that the Project menu can jump to.
public enum ProjectMenuSection: String, CaseIterable, Identifiable, Sendable {
    case overview, chat, deploy, database, environment

    public var id: String { rawValue }

    public var title: LocalizedStringKey {
        switch self {
        case .overview: return "Overview"
        case .chat: return "Chat"
        case .deploy: return "Deploy"
        case .database: return "Database"
        case .environment: return "Environment Variables"
        }
    }
}

extension Notification.Name {
    /// Posted by `AppRouter.showProjectSection(_:)`; `userInfo["section"]` is a `ProjectMenuSection` raw value.
    public static let d1vShowProjectSection = Notification.Name("ai.d1v.showProjectSection")
}

extension View {
    /// `refreshable` that also reloads on File > Refresh (⌘R). Lists have no pull-to-refresh on the
    /// Mac, so the menu command is the only way to ask a screen for fresh data there.
    public func refreshableOnCommand(_ action: @escaping @MainActor @Sendable () async -> Void) -> some View {
        modifier(RefreshOnCommand(action: action))
    }
}

private struct RefreshOnCommand: ViewModifier {
    @Environment(AppRouter.self) private var router
    let action: @MainActor @Sendable () async -> Void

    func body(content: Content) -> some View {
        content
            .refreshable { await action() }
            .onChange(of: router.refreshToken) { _, _ in
                Task { await action() }
            }
    }
}
