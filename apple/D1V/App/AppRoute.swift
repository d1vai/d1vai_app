import Observation
import SwiftUI

/// Top-level destinations. One enum drives the iPhone tab bar and the iPad / Mac sidebar.
public enum AppRoute: String, CaseIterable, Identifiable, Hashable, Sendable {
    case projects, terminal, community, plan, settings, account

    public var id: String { rawValue }

    /// Tabs on iPhone (and any compact-width window).
    public static let tabs: [AppRoute] = [.projects, .terminal, .community, .account]
    /// Sidebar rows on iPad and Mac.
    public static let sidebar: [AppRoute] = [.projects, .terminal, .community, .plan, .settings]

    public var title: LocalizedStringKey {
        switch self {
        case .projects: return "Projects"
        case .terminal: return "Terminal"
        case .community: return "Community"
        case .plan: return "Plan & Usage"
        case .settings: return "Settings"
        case .account: return "Account"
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
        }
    }

    /// The sidebar row that stands in for this route (Account lives under Settings there).
    var sidebarEquivalent: AppRoute { self == .account ? .settings : self }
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

    public init() {}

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
              let route = AppRoute(rawValue: (url.host ?? "").lowercased()) else {
            return false
        }
        open(route)
        return true
    }
}
