import SwiftUI

/// Switches between launch, login and the signed-in shell, and receives deep links.
struct RootView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            switch environment.auth.phase {
            case .restoring:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .signedOut:
                LoginView()
            case .signedIn:
                MainNavigationView()
                    .modifier(ShellPresentation())
                    .modifier(RouteRestoration())
            }
        }
        #if DEBUG
        .preferredColorScheme(RootView.demoColorScheme)
        #endif
        .animation(.default, value: environment.auth.phase)
        .task {
            #if DEBUG
            // `-demoRoute login…` shows the sign-in screen in demo mode, for screenshots.
            if environment.isDemo, DemoMode.route?.hasPrefix("login") == true {
                environment.auth.signOut()
            }
            #endif
            await environment.auth.restore()
        }
        .task(id: environment.auth.phase) {
            if environment.auth.phase == .signedIn {
                ShellActionCenter.shared.attach(environment)
                #if DEBUG
                // `-demoRoute chat` opens a project's chat directly, for screenshots.
                if environment.isDemo, let project = DemoChat.routeProject {
                    environment.router.open(project)
                    // The chat's destination is registered by the project screen, so push it
                    // once that screen is up.
                    Task {
                        try? await Task.sleep(for: .milliseconds(600))
                        if environment.router.projectsPath.count == 1 {
                            environment.router.projectsPath.append(ProjectDetailRoute.chat)
                        }
                    }
                }
                #endif
                #if os(macOS)
                // Sign-in, or launch while signed in: this device's default D1V project for the
                // local daemon (waits for the daemon to connect when it is not yet).
                environment.ensureDefaultEnvironment()
                #endif
                await environment.membership.refresh()
            } else if environment.auth.phase == .signedOut {
                environment.resetUserState()
            }
        }
        .onOpenURL { environment.handle(url: $0) }
        #if os(macOS)
        // The user is known only once it is loaded (or restored from the cache).
        .onChange(of: environment.auth.user?.id) { _, _ in environment.ensureDefaultEnvironment() }
        #endif
        .onChange(of: scenePhase) { _, phase in
            // Back in the foreground: plan usage and projects may have changed elsewhere.
            if phase == .active {
                Task { await environment.refreshOnForeground() }
            }
        }
        .modifier(CommerceLifecycle())
    }
}

#if DEBUG
extension RootView {
    /// `-demoAppearance light|dark` forces the appearance for screenshots (the Mac has no per-app switch).
    static var demoColorScheme: ColorScheme? {
        switch UserDefaults.standard.string(forKey: "demoAppearance") {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
}
#endif

/// Tab bar in compact width, sidebar otherwise. macOS always uses the sidebar.
struct MainNavigationView: View {
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    var body: some View {
        #if os(iOS)
        if horizontalSizeClass == .compact {
            TabRootView()
        } else {
            SidebarRootView()
        }
        #else
        SidebarRootView()
        #endif
    }
}

/// iPhone layout: Projects, Terminal, Community, Account. Plan & Usage and Settings open as sheets.
struct TabRootView: View {
    @Environment(AppRouter.self) private var router

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.tab) {
            ForEach(AppRoute.tabs) { route in
                RouteStack(route: route)
                    .tabItem { Label(route.title, systemImage: route.systemImage) }
                    .tag(route)
            }
        }
        .sheet(item: $router.sheet) { route in
            NavigationStack {
                RouteContent(route: route)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { router.sheet = nil }
                        }
                    }
            }
        }
    }
}

/// iPad and Mac layout: sidebar plus a detail stack.
struct SidebarRootView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(AppRouter.self) private var router
    @Environment(AuthStore.self) private var auth
    @Environment(MembershipStore.self) private var membership
    @State private var footerHovering = false
    @State private var showsAccountMenu = false
    #if os(macOS)
    @State private var localSidebar = LocalSidebarState()
    #endif

    var body: some View {
        NavigationSplitView {
            List(selection: selection) {
                // With the local workbench the sidebar belongs to the sessions; the cloud screens
                // are in the account menu at the bottom.
                if !SidebarRootView.routesLiveInAccountMenu {
                    ForEach(AppRoute.sidebar) { route in
                        Label(route.title, systemImage: route.systemImage)
                            .tag(SidebarItem.route(route))
                    }
                }
                #if os(macOS)
                if LocalWorkbench.isAvailable {
                    // New Session, Search, Background Tasks, then the sessions by project folder.
                    LocalSessionsSidebarSections(store: environment.localAgent, ui: localSidebar)
                } else {
                    Section("On This Mac") {
                        Button {
                            router.shellSheet = .openFolder
                        } label: {
                            Label("Open Folder…", systemImage: "folder")
                        }
                        .buttonStyle(.plain)
                    }
                }
                #endif
            }
            #if os(macOS)
            .modifier(LocalSessionsSidebarBehavior(ui: localSidebar))
            #endif
            .navigationTitle(Text(verbatim: "D1V"))
            #if os(macOS)
            .navigationSplitViewColumnWidth(
                min: LocalWorkbench.isAvailable ? 230 : 200,
                ideal: LocalWorkbench.isAvailable ? 280 : 230,
                max: LocalWorkbench.isAvailable ? 420 : 320
            )
            #endif
            .safeAreaInset(edge: .bottom, spacing: 0) { accountFooter }
        } detail: {
            RouteStack(route: router.selection)
                .id(router.selection)
        }
        .navigationSplitViewStyle(.balanced)
        .onAppear { router.sheet = nil }
        #if os(macOS)
        .task {
            // Attach to a daemon that is already running, for the badge; the workbench starts one.
            if LocalWorkbench.isAvailable { environment.localAgent.connect(launchDaemon: false) }
        }
        #endif
    }

    /// The selected row: the route, or the local session the workbench shows.
    private var selection: Binding<SidebarItem?> {
        Binding(get: {
            #if os(macOS)
            if router.selection == .workbench, LocalWorkbench.isAvailable {
                // The New Session page selects no session.
                if NewSessionCenter.shared.isPresented { return nil }
                return environment.localAgent.selectedSessionId.map(SidebarItem.session)
            }
            #endif
            return .route(router.selection)
        }, set: { item in
            switch item {
            case .route(let route)?:
                router.selection = route
            case .session(let sessionId)?:
                #if os(macOS)
                LocalSessionActions.select(sessionId, store: environment.localAgent, router: router)
                #endif
                _ = sessionId
            case nil:
                break
            }
        })
    }

    /// Who is signed in and on which plan, with shortcuts to the account-level screens.
    private var accountFooter: some View {
        #if os(macOS)
        // A menu flattens its label on the Mac, so the row is a button: it opens the account
        // menu where that holds the cloud screens, and Plan & Usage otherwise.
        Button {
            if SidebarRootView.routesLiveInAccountMenu {
                showsAccountMenu.toggle()
            } else {
                router.open(.plan)
            }
        } label: {
            accountRow
        }
        .buttonStyle(.plain)
        .contextMenu { accountMenuItems }
        .onHover { footerHovering = $0 }
        .help(SidebarRootView.routesLiveInAccountMenu ? Text("Account") : Text("Plan & Usage"))
        .popover(isPresented: $showsAccountMenu, arrowEdge: .top) {
            AccountMenuPopover(isPresented: $showsAccountMenu)
        }
        .padding(DS.Spacing.s)
        .accessibilityLabel(Text("Account"))
        .accessibilityValue(Text(verbatim: "\(auth.user?.displayName ?? ""), \(membership.plan.displayName)"))
        #else
        Menu {
            accountMenuItems
        } label: {
            accountRow
        }
        .buttonStyle(.plain)
        .tint(.primary)
        .padding(DS.Spacing.s)
        .accessibilityLabel(Text("Account"))
        .accessibilityValue(Text(verbatim: "\(auth.user?.displayName ?? ""), \(membership.plan.displayName)"))
        #endif
    }

    /// True where the sidebar lists local sessions and the cloud screens moved to the account menu.
    static var routesLiveInAccountMenu: Bool {
        #if os(macOS)
        LocalWorkbench.isAvailable
        #else
        false
        #endif
    }

    @ViewBuilder
    private var accountMenuItems: some View {
        if SidebarRootView.routesLiveInAccountMenu {
            ForEach([AppRoute.projects, .terminal, .community]) { route in
                Button {
                    router.open(route)
                } label: {
                    Label(route.title, systemImage: route.systemImage)
                }
            }
            Divider()
        }
        Button {
            router.open(.plan)
        } label: {
            Label("Plan & Usage", systemImage: AppRoute.plan.systemImage)
        }
        Button {
            router.open(.settings)
        } label: {
            Label("Settings", systemImage: AppRoute.settings.systemImage)
        }
        Divider()
        Button {
            HelpLinks.openDocs(router: router)
        } label: {
            Label("Help & Docs", systemImage: "questionmark.circle")
        }
    }

    private var accountRow: some View {
        HStack(spacing: DS.Spacing.s) {
            Image(systemName: "person.crop.circle.fill")
                .font(.title2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(verbatim: auth.user?.displayName ?? "")
                .font(.subheadline)
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            PlanBadge(membership.plan)
        }
        .padding(.horizontal, DS.Spacing.m)
        .padding(.vertical, DS.Spacing.s)
        .background(footerHovering || showsAccountMenu ? AnyShapeStyle(.quaternary.opacity(0.7)) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
    }
}

#if os(macOS)
/// The menu behind the account row of the sidebar: who is signed in, then the cloud screens
/// (projects, terminal, community, plan, settings) and help.
private struct AccountMenuPopover: View {
    @Environment(AppRouter.self) private var router
    @Environment(AuthStore.self) private var auth
    @Environment(MembershipStore.self) private var membership
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: DS.Spacing.s) {
                Text(verbatim: auth.user?.displayName ?? "")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: DS.Spacing.s)
                PlanBadge(membership.plan)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            Divider().padding(.vertical, 2)
            ForEach([AppRoute.projects, .terminal, .community]) { route in
                row(route.title, systemImage: route.systemImage, selected: router.selection == route) { router.open(route) }
            }
            Divider().padding(.vertical, 2)
            ForEach([AppRoute.plan, .settings]) { route in
                row(route.title, systemImage: route.systemImage, selected: router.selection == route) { router.open(route) }
            }
            row("Help & Docs", systemImage: "questionmark.circle", selected: false) { HelpLinks.openDocs(router: router) }
        }
        .padding(6)
        .frame(width: 232)
    }

    private func row(_ title: LocalizedStringKey, systemImage: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            isPresented = false
            action()
        } label: {
            HStack(spacing: DS.Spacing.s) {
                Image(systemName: systemImage)
                    .frame(width: 20)
                    .foregroundStyle(.secondary)
                Text(title)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
#endif

/// A route's root view inside its own navigation stack.
struct RouteStack: View {
    @Environment(AppRouter.self) private var router
    let route: AppRoute

    var body: some View {
        if route == .projects {
            @Bindable var router = router
            NavigationStack(path: $router.projectsPath) {
                RouteContent(route: route)
            }
        } else {
            NavigationStack {
                RouteContent(route: route)
            }
        }
    }
}

/// Maps a route to the feature view that owns it. Feature views set their own navigation title
/// and must not create another `NavigationStack`.
struct RouteContent: View {
    let route: AppRoute

    var body: some View {
        switch route {
        case .projects: ProjectsView()
        case .terminal: TerminalRootView()
        case .community: CommunityView()
        case .plan: PlanUsageView()
        case .settings: SettingsView()
        case .account: AccountView()
        case .workbench:
            #if os(macOS)
            WorkbenchView()
            #else
            EmptyView()
            #endif
        case .tasks:
            #if os(macOS)
            BackgroundTasksView()
            #else
            EmptyView()
            #endif
        }
    }
}

/// Sheets and prompts that belong to the app shell rather than to one screen:
/// New Project (⌘N, quick action, Dock menu), Open Folder (Mac) and Help.
struct ShellPresentation: ViewModifier {
    @Environment(AppRouter.self) private var router
    @Environment(MembershipStore.self) private var membership
    @State private var showLimitAlert = false

    func body(content: Content) -> some View {
        @Bindable var router = router
        content
            .sheet(item: $router.shellSheet) { sheet in
                switch sheet {
                case .newProject:
                    NewProjectView()
                case .openFolder:
                    #if os(macOS)
                    OpenFolderView()
                    #else
                    EmptyView()
                    #endif
                case .help:
                    #if os(iOS)
                    SafariView(url: HelpLinks.docs).ignoresSafeArea()
                    #else
                    EmptyView()
                    #endif
                }
            }
            .onChange(of: router.shellSheet, initial: true) { _, sheet in
                // Check the plan before showing the form, like the New Project button does.
                if sheet == .newProject, !membership.canCreateProject {
                    router.shellSheet = nil
                    showLimitAlert = true
                }
            }
            .planLimitAlert(isPresented: $showLimitAlert, error: .projectLimitReached(message: ""))
            #if DEBUG
            .task { openDemoRoute() }
            #endif
    }

    #if DEBUG
    private static var didOpenDemoRoute = false

    /// `-demoRoute terminal…|community…|plan|settings|open-folder|new-project|help` for screenshots.
    private func openDemoRoute() {
        guard !ShellPresentation.didOpenDemoRoute, let route = DemoMode.route else { return }
        ShellPresentation.didOpenDemoRoute = true
        if route.hasPrefix("terminal") {
            router.open(.terminal)
        } else if route.hasPrefix("community") {
            router.open(.community)
        } else if route == "open-folder" {
            router.shellSheet = .openFolder
        } else if route == "new-project" {
            router.shellSheet = .newProject
        } else if route == "help" {
            router.shellSheet = .help
        } else if let destination = AppRoute(rawValue: route), destination.isAvailable {
            router.open(destination)
        }
    }
    #endif
}

/// Remembers the selected sidebar row and tab across launches.
struct RouteRestoration: ViewModifier {
    static let routeKey = "shell.lastRoute"

    @Environment(AppRouter.self) private var router
    @Environment(AppEnvironment.self) private var environment
    @AppStorage(RouteRestoration.routeKey) private var storedRoute = ""
    @State private var restored = false

    func body(content: Content) -> some View {
        content
            .onAppear(perform: restore)
            .onChange(of: router.selection) { _, route in
                if restored, !environment.isDemo { storedRoute = route.rawValue }
            }
            .onChange(of: router.tab) { _, route in
                if restored, !environment.isDemo { storedRoute = route.rawValue }
            }
    }

    private func restore() {
        guard !restored else { return }
        restored = true
        // Demo launches always start from Projects (or `-demoRoute`), so screenshots are repeatable.
        guard !environment.isDemo, let route = AppRoute(rawValue: storedRoute), route != .projects, route.isAvailable,
              router.selection == .projects, router.tab == .projects else { return }
        router.selection = route.sidebarEquivalent
        if AppRoute.tabs.contains(route) { router.tab = route }
    }
}
