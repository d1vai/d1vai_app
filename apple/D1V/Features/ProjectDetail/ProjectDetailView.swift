import SwiftUI

/// Project detail screen. Pushed onto the Projects stack; do not wrap in a `NavigationStack`.
///
/// Compact width shows the overview with a list of sections that push. Regular width (iPad, Mac)
/// shows a section column next to the selected section.
struct ProjectDetailView: View {
    let project: Project

    @Environment(AppEnvironment.self) private var environment
    @State private var store: ProjectDetailStore?

    init(project: Project) {
        self.project = project
    }

    var body: some View {
        Group {
            if let store {
                ProjectDetailContainer(store: store)
            } else {
                Color.clear
            }
        }
        .navigationTitle(Text(verbatim: store?.project.name ?? project.name))
        .inlineNavigationTitle()
        .onAppear {
            guard store == nil else { return }
            let created = ProjectDetailStore(project: project, api: environment.api, projectList: environment.projectList)
            if environment.isDemo { created.pollInterval = .milliseconds(900) }
            store = created
            // Not tied to a view task: pushing a section cancels those.
            Task { await created.refreshProject() }
        }
    }
}

private struct ProjectDetailContainer: View {
    let store: ProjectDetailStore

    @Environment(AppRouter.self) private var router
    @State private var selection: ProjectSection? = .overview
    /// Width this screen actually gets. An iPad with the app sidebar open is narrower than its
    /// size class suggests, so the layout follows the measured width.
    @State private var width: CGFloat?

    private var isCompact: Bool { (width ?? 0) < DetailLayout.sideColumnMinWidth }

    var body: some View {
        Group {
            if width == nil {
                Color.clear
            } else if isCompact {
                ProjectOverviewView(store: store, openSection: nil)
            } else {
                HStack(spacing: 0) {
                    sectionColumn
                    Divider()
                    SectionContent(section: selection ?? .overview, store: store) { selection = $0 }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { newWidth in
            let first = width == nil
            width = newWidth
            if first { applyLaunchRoute() }
        }
        .detailChrome(store)
        .onReceive(NotificationCenter.default.publisher(for: .d1vShowProjectSection)) { note in
            guard let raw = note.userInfo?["section"] as? String,
                  let menu = ProjectMenuSection(rawValue: raw) else { return }
            show(menu)
        }
        .navigationDestination(for: ProjectDetailRoute.self) { route in
            destination(for: route)
        }
    }

    private var sectionColumn: some View {
        List(selection: $selection) {
            ForEach(ProjectSection.allCases) { section in
                Label(section.title, systemImage: section.systemImage)
                    .tag(section)
            }
        }
        .listStyle(.sidebar)
        .frame(width: 216)
        .accessibilityLabel(Text("Project Sections"))
    }

    @ViewBuilder
    private func destination(for route: ProjectDetailRoute) -> some View {
        switch route {
        case .section(let section):
            SectionContent(section: section, store: store, openSection: nil)
                .navigationTitle(section.title)
                .inlineNavigationTitle()
                .detailChrome(store)
        case .chat:
            ProjectChatView(project: store.project)
        case .deploymentLog(let deployment):
            DeploymentLogView(store: store, deployment: deployment)
                .detailChrome(store)
        case .table(let table, let scope):
            DatabaseTableView(store: store, table: table, scope: scope)
                .detailChrome(store)
        case .commit(let commit):
            CommitDiffView(store: store, commit: commit)
                .detailChrome(store)
        }
    }

    /// Jumps to the section picked in the Project menu (macOS) or by a keyboard shortcut.
    private func show(_ menu: ProjectMenuSection) {
        // The menu also works from the chat, a log or a table: go back to this screen first, so
        // the section is not selected underneath whatever is on top, and Chat is not pushed twice.
        if router.projectsPath.count > 1 {
            router.projectsPath.removeLast(router.projectsPath.count - 1)
        }
        let section: ProjectSection
        switch menu {
        case .chat:
            router.projectsPath.append(ProjectDetailRoute.chat)
            return
        case .overview: section = .overview
        case .deploy: section = .deployments
        case .database: section = .database
        case .environment: section = .environment
        }
        if isCompact {
            if section != .overview { router.projectsPath.append(ProjectDetailRoute.section(section)) }
        } else {
            selection = section
        }
    }

    /// DEBUG: `-demoDetail <section>[/<sub>]` opens a section directly, for screenshots.
    private func applyLaunchRoute() {
        #if DEBUG
        // `-demoRoute chat` / `chat-empty`: the root view opened the project; continue into its chat.
        if DemoChat.routeProject?.id == store.project.id, DemoRoute.once("chat-pushed") {
            router.projectsPath.append(ProjectDetailRoute.chat)
            return
        }
        guard let section = DemoLaunch.takeSection() else { return }
        if isCompact {
            if section != .overview { router.projectsPath.append(ProjectDetailRoute.section(section)) }
        } else {
            selection = section
        }
        #endif
    }
}

/// The view for one section. `openSection` is set when sections are switched in place (regular width).
struct SectionContent: View {
    let section: ProjectSection
    let store: ProjectDetailStore
    let openSection: ((ProjectSection) -> Void)?

    var body: some View {
        switch section {
        case .overview: ProjectOverviewView(store: store, openSection: openSection)
        case .deployments: DeploymentsView(store: store)
        case .environment: EnvVarsView(store: store)
        case .domains: DomainsView(store: store)
        case .database: DatabaseView(store: store)
        case .analytics: AnalyticsView(store: store)
        case .storage: StorageView(store: store)
        case .payments: PaymentsView(store: store)
        case .git: RepositoryView(store: store)
        }
    }
}

#if DEBUG
/// Launch arguments that jump straight to a screen in demo mode:
/// `-demoDetail deployments/log`, `-demoDetail database/table`, `-demoDetail overview/edit` …
enum DemoLaunch {
    private static var pendingSection: ProjectSection?
    private static var pendingSub: String?
    private static var parsed = false

    private static func parse() {
        guard !parsed else { return }
        parsed = true
        let parts = (UserDefaults.standard.string(forKey: "demoDetail") ?? "").split(separator: "/").map(String.init)
        pendingSection = parts.first.flatMap(ProjectSection.init(rawValue:))
        pendingSub = parts.count > 1 ? parts[1] : nil
    }

    /// True when the launch asked for a project detail screen.
    static var isRequested: Bool {
        parse()
        return pendingSection != nil
    }

    static func takeSection() -> ProjectSection? {
        parse()
        defer { pendingSection = nil }
        return pendingSection
    }

    /// Returns true once for the given sub-route (`log`, `table`, `release` …).
    static func take(_ sub: String) -> Bool {
        parse()
        guard pendingSection == nil, pendingSub == sub else { return false }
        pendingSub = nil
        return true
    }
}

#Preview {
    NavigationStack {
        ProjectDetailView(project: DemoData.projects[0])
    }
    .appEnvironment(.demo())
}
#endif
