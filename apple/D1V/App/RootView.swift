import SwiftUI

/// Switches between launch, login and the signed-in shell, and receives deep links.
struct RootView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var scenePhase
    /// The local workbench without an account, chosen at the last launch.
    @AppStorage("localWorkbench.localOnly") private var rememberedLocalOnly = false

    var body: some View {
        Group {
            switch environment.auth.phase {
            case .restoring:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .signedOut:
                if environment.isLocalOnly {
                    // The local workbench without an account (offered on the sign-in
                    // screen): local and LAN models only.
                    MainNavigationView()
                        .modifier(ShellPresentation())
                } else {
                    LoginView()
                }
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
            #if os(macOS)
            // Chosen before: open the local workbench again instead of the sign-in screen.
            if environment.auth.phase == .signedOut, rememberedLocalOnly, LocalWorkbench.isAvailable {
                environment.isLocalOnly = true
                // Without an account the cloud screens only say "requires authentication": open
                // the workbench, which starts the local agent and lists the recent sessions.
                if !AppRoute.localSidebar.contains(environment.router.selection) {
                    environment.router.selection = .workbench
                }
            }
            #endif
        }
        #if os(macOS)
        .onChange(of: environment.isLocalOnly) { _, localOnly in rememberedLocalOnly = localOnly }
        #endif
        .task(id: environment.auth.phase) {
            if environment.auth.phase == .signedIn {
                environment.isLocalOnly = false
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
                #if os(iOS)
                let computers = environment.remoteComputers
                Task { await computers.register() }
                #endif
                await environment.membership.refresh()
            } else if environment.auth.phase == .signedOut {
                environment.resetUserState()
                #if os(macOS)
                // The reset goes back to Projects and drops the local agent's connection. Used
                // without an account, that leaves a screen that only says it requires
                // authentication: open the workbench, which connects again and lists the sessions.
                if rememberedLocalOnly, LocalWorkbench.isAvailable {
                    environment.isLocalOnly = true
                    environment.router.selection = .workbench
                }
                #endif
            }
        }
        .onOpenURL { environment.handle(url: $0) }
        #if os(macOS)
        // The user is known only once it is loaded (or restored from the cache).
        .onChange(of: environment.auth.user?.id) { _, _ in
            environment.ensureDefaultEnvironment()
            environment.checkCloudComputerAccount()
        }
        // A phone asking to be let in: the sheet opens over whatever is on screen.
        .modifier(CloudComputerRequestPresentation())
        #endif
        .onChange(of: scenePhase) { _, phase in
            // Back in the foreground: plan usage and projects may have changed elsewhere.
            if phase == .active {
                Task { await environment.refreshOnForeground() }
            }
            #if os(iOS)
            if phase != .inactive { environment.remoteScenePhase(isActive: phase == .active) }
            #endif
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

/// iPhone layout: Projects, Computers, Terminal, Community, Account. Plan & Usage and Settings open as sheets.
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
    @Environment(\.cloudAvailability) private var cloudAvailability
    @State private var footerHovering = false
    @State private var showsAccountMenu = false
    #if os(macOS)
    @State private var localSidebar = LocalSidebarState()
    #endif

    var body: some View {
        NavigationSplitView {
            // The account row sits under the list, not in a safe area inset: an inset lets the
            // list scroll under it, and the row has no background of its own, so the session
            // names showed through it. As a sibling the list ends above the row, and the
            // sidebar's own material fills the space below the separator.
            VStack(spacing: 0) {
                List(selection: selection) {
                    // With the local workbench the sidebar belongs to the sessions; the cloud screens
                    // are in the account menu at the bottom.
                    if !SidebarRootView.routesLiveInAccountMenu {
                        ForEach(AppRoute.sidebar) { route in
                            let gate = OnlineGate.make(requiresCloud: route.requiresCloud, availability: cloudAvailability)
                            Label(route.title, systemImage: route.systemImage)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .requiresOnline(route.requiresCloud)
                                .selectionDisabled(gate.isBlocked)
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
                .tint(Color.gray)
                #endif
                .navigationTitle(Text(verbatim: "D1V"))
                Divider()
                #if os(macOS) && DIRECT_DISTRIBUTION
                UpdateFooter(store: environment.localAgent)
                #endif
                #if os(macOS)
                if LocalWorkbench.isAvailable {
                    HStack(spacing: 12) {
                        accountFooter
                        LocalUsageRings(store: environment.localAgent) {
                            // A page, not a popover: a popover closes when a sign-in opens the browser.
                            SettingsTabRequest.providers()
                            router.open(.settings)
                        }
                    }
                    .padding(.horizontal, DS.Spacing.s)
                } else { accountFooter }
                #else
                accountFooter
                #endif
            }
            #if os(macOS)
            .navigationSplitViewColumnWidth(
                min: LocalWorkbench.isAvailable ? 230 : 200,
                ideal: LocalWorkbench.isAvailable ? 280 : 230,
                max: LocalWorkbench.isAvailable ? 420 : 320
            )
            #endif
        } detail: {
            RouteStack(route: router.selection)
                .id(router.selection)
        }
        .navigationSplitViewStyle(.balanced)
        #if os(macOS)
        .environment(localSidebar)
        #endif
        .onAppear { router.sheet = nil }
        #if os(macOS)
        .task {
            // The sidebar lists this Mac's sessions on every page, so it starts the daemon itself:
            // on a new Mac none is running, and waiting for one would show "Starting…" forever.
            if LocalWorkbench.isAvailable { environment.localAgent.connect(launchDaemon: true) }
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
                // A cloud screen cannot be picked while offline (its row is dimmed too).
                guard !OnlineGate.make(requiresCloud: route.requiresCloud, availability: cloudAvailability).isBlocked else { return }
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
    @ViewBuilder
    private var accountFooter: some View {
        if auth.isSignedIn {
            signedInFooter
        } else {
            LocalOnlyFooter()
        }
    }

    private var signedInFooter: some View {
        #if os(macOS)
        // A menu flattens its label on the Mac, so the row is a button: it opens the account
        // menu where that holds the cloud screens, and Plan & Usage otherwise.
        Button {
            if SidebarRootView.routesLiveInAccountMenu {
                showsAccountMenu.toggle()
            } else if cloudAvailability == .available {
                router.open(.plan)
            } else {
                router.open(.settings)
            }
        } label: {
            accountRow
        }
        .buttonStyle(.plain)
        .contextMenu { accountMenuItems }
        .onHover { footerHovering = $0 }
        .help(cloudComputerState.dotSummary.map { Text(verbatim: $0) }
              ?? (SidebarRootView.routesLiveInAccountMenu ? Text("Account") : Text("Plan & Usage")))
        .popover(isPresented: $showsAccountMenu, arrowEdge: .top) {
            AccountMenuPopover(remote: environment.localAgent.remote, isPresented: $showsAccountMenu)
        }
        .padding(DS.Spacing.s)
        .accessibilityLabel(Text("Account"))
        .accessibilityValue(Text(verbatim: [accountNickname, cloudComputerState.dotSummary].compactMap { $0 }.joined(separator: ", ")))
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
        .accessibilityValue(Text(verbatim: accountNickname))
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

    #if os(macOS)
    /// Cloud Computer for the account row: off where the account menu does not offer it.
    private var cloudComputerState: CloudComputerState {
        let remote = environment.localAgent.remote
        return SidebarRootView.routesLiveInAccountMenu && remote.isSupported ? remote.state : .off
    }
    #endif

    @ViewBuilder
    private var accountMenuItems: some View {
        #if os(macOS)
        if SidebarRootView.routesLiveInAccountMenu, environment.localAgent.remote.isSupported {
            Button {
                SettingsTabRequest.cloudComputer()
                router.open(.settings)
            } label: {
                Label("Cloud Computer Settings", systemImage: "macbook.and.iphone")
            }
            Divider()
        }
        #endif
        if SidebarRootView.routesLiveInAccountMenu {
            ForEach([AppRoute.projects, .terminal, .community]) { route in
                let gate = OnlineGate.make(requiresCloud: true, availability: cloudAvailability)
                Button {
                    router.open(route)
                } label: {
                    Label(route.title, systemImage: gate.menuIcon(route.systemImage))
                }
                .disabled(gate.isBlocked)
                .help(Text(gate.message ?? ""))
            }
            Divider()
        }
        let planGate = OnlineGate.make(requiresCloud: true, availability: cloudAvailability)
        Button {
            router.open(.plan)
        } label: {
            Label("Plan & Usage", systemImage: planGate.menuIcon(AppRoute.plan.systemImage))
        }
        .disabled(planGate.isBlocked)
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

    private var accountNickname: String { auth.user?.profileName ?? "" }

    private var accountRow: some View {
        HStack(spacing: DS.Spacing.s) {
            UserAvatar(url: auth.user?.picture ?? "", name: accountNickname, size: 24)
                #if os(macOS)
                .overlay(alignment: .bottomTrailing) { CloudComputerDot(state: cloudComputerState) }
                #endif
            Text(verbatim: accountNickname)
                .font(.subheadline)
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Spacing.m)
        .padding(.vertical, DS.Spacing.s)
        .background(footerHovering || showsAccountMenu ? AnyShapeStyle(.quaternary.opacity(0.7)) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
    }
}

#if os(macOS)
/// The menu behind the account row of the sidebar: who is signed in and Cloud Computer, then the
/// cloud screens (projects, terminal, community, plan, settings) and help.
struct AccountMenuPopover: View {
    static let width: CGFloat = 240

    @Environment(AppRouter.self) private var router
    @Environment(AuthStore.self) private var auth
    @Environment(MembershipStore.self) private var membership
    let remote: LocalRemoteControl
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: DS.Spacing.s) {
                UserAvatar(url: auth.user?.picture ?? "", name: auth.user?.profileName ?? "", size: 24)
                Text(verbatim: auth.user?.profileName ?? "")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: DS.Spacing.s)
                PlanBadge(membership.plan)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            CloudComputerMenuRow(remote: remote) { isPresented = false }
            Divider().padding(.vertical, 2)
            ForEach([AppRoute.projects, .terminal, .community]) { route in
                row(route.title, systemImage: route.systemImage, selected: router.selection == route) { router.open(route) }
                    .requiresOnline(route.requiresCloud)
            }
            Divider().padding(.vertical, 2)
            ForEach([AppRoute.plan, .settings]) { route in
                row(route.title, systemImage: route.systemImage, selected: router.selection == route) { router.open(route) }
                    .requiresOnline(route.requiresCloud)
            }
            row("Help & Docs", systemImage: "questionmark.circle", selected: false) { HelpLinks.openDocs(router: router) }
        }
        .padding(6)
        .frame(width: AccountMenuPopover.width)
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
    @Environment(\.isOnline) private var isOnline
    let route: AppRoute

    var body: some View {
        RouteStackContent(route: route)
            // A cloud screen opened before the connection dropped keeps its saved data.
            .safeAreaInset(edge: .top, spacing: 0) {
                if route.requiresCloud, !isOnline { OfflineBanner() }
            }
    }
}

private struct RouteStackContent: View {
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
        case .computers:
            #if os(iOS)
            RemoteComputersView()
            #else
            EmptyView()
            #endif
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

    /// `-demoRoute computers|terminal…|community…|plan|settings|open-folder|new-project|help` for screenshots.
    private func openDemoRoute() {
        guard !ShellPresentation.didOpenDemoRoute, let route = DemoMode.route else { return }
        ShellPresentation.didOpenDemoRoute = true
        if route.hasPrefix("terminal") {
            router.open(.terminal)
        } else if route.hasPrefix("computers") {
            router.open(.computers)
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
    @State private var launchRoute: AppRoute?
    @State private var fallbackApplied = false
    @Environment(\.cloudAvailability) private var cloudAvailability

    func body(content: Content) -> some View {
        content
            .onAppear(perform: restore)
            // Offline at launch (the first path update comes a moment after the window): open
            // the local workbench instead of a cloud screen, unless the user moved on already.
            .onChange(of: cloudAvailability) { _, availability in applyLaunchFallback(availability) }
            .onChange(of: router.selection) { _, route in
                // The workbench shown because of an offline launch is not the user's choice.
                if restored, !environment.isDemo, !fallbackApplied { storedRoute = route.rawValue }
                fallbackApplied = false
            }
            .onChange(of: router.tab) { _, route in
                if restored, !environment.isDemo { storedRoute = route.rawValue }
            }
    }

    /// Offline at launch (the first path update may come a moment after the window): open the
    /// local workbench instead of a cloud screen, unless the user moved on already.
    private func applyLaunchFallback(_ availability: CloudAvailability) {
        guard let launch = launchRoute, router.selection == launch else { return }
        let gate = OnlineGate.make(requiresCloud: true, availability: availability)
        let next = AppRoute.launchRoute(launch, gate: gate, workbenchAvailable: AppRoute.localSidebar.contains(.workbench))
        guard next != launch else { return }
        launchRoute = nil
        fallbackApplied = true
        router.selection = next
    }

    private func restore() {
        guard !restored else { return }
        restored = true
        defer {
            launchRoute = router.selection
            applyLaunchFallback(cloudAvailability)
            // Only a launch counts: losing the connection later keeps the screen (and its
            // saved data) where it is.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(10))
                launchRoute = nil
            }
        }
        // Demo launches always start from Projects (or `-demoRoute`), so screenshots are repeatable.
        guard !environment.isDemo, let route = AppRoute(rawValue: storedRoute), route != .projects, route.isAvailable,
              router.selection == .projects, router.tab == .projects else { return }
        router.selection = route.sidebarEquivalent
        if AppRoute.tabs.contains(route) { router.tab = route }
    }
}

/// The account row of the sidebar for the local workbench used without an account: says so,
/// and offers sign-in, which needs the connection.
struct LocalOnlyFooter: View {
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        HStack(spacing: DS.Spacing.s) {
            Image(systemName: "laptopcomputer")
                .foregroundStyle(.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text("Not signed in")
                    .font(.subheadline)
                Text("Local and LAN models only")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            Button("Sign In") { environment.isLocalOnly = false }
                .controlSize(.small)
                .requiresOnline(true)
                // Signing in needs the connection, not an account.
                .environment(\.cloudAvailability, environment.connectivity.isOnline ? .available : .offline)
        }
        .padding(.horizontal, DS.Spacing.m)
        .padding(.vertical, DS.Spacing.s)
        .padding(DS.Spacing.s)
        .accessibilityElement(children: .contain)
    }
}
