import SwiftUI

/// Switches between launch, login and the signed-in shell, and receives deep links.
struct RootView: View {
    @Environment(AppEnvironment.self) private var environment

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
            }
        }
        .animation(.default, value: environment.auth.phase)
        .task { await environment.auth.restore() }
        .task(id: environment.auth.phase) {
            if environment.auth.phase == .signedIn {
                #if DEBUG
                // `-demoRoute chat` opens a project's chat directly, for screenshots.
                if environment.isDemo, let project = DemoChat.routeProject {
                    environment.router.open(project)
                }
                #endif
                await environment.membership.refresh()
            } else if environment.auth.phase == .signedOut {
                environment.resetUserState()
            }
        }
        .onOpenURL { environment.handle(url: $0) }
    }
}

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
    @Environment(AppRouter.self) private var router
    @Environment(AuthStore.self) private var auth
    @Environment(MembershipStore.self) private var membership

    var body: some View {
        NavigationSplitView {
            List(selection: selection) {
                ForEach(AppRoute.sidebar) { route in
                    Label(route.title, systemImage: route.systemImage)
                        .tag(route)
                }
            }
            .navigationTitle(Text(verbatim: "D1V"))
            #if os(macOS)
            .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 300)
            #endif
            .safeAreaInset(edge: .bottom) { accountFooter }
        } detail: {
            RouteStack(route: router.selection)
                .id(router.selection)
        }
        .onAppear { router.sheet = nil }
    }

    private var selection: Binding<AppRoute?> {
        Binding(get: { router.selection }, set: { if let route = $0 { router.selection = route } })
    }

    private var accountFooter: some View {
        HStack(spacing: DS.Spacing.s) {
            Image(systemName: "person.crop.circle.fill")
                .font(.title2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(verbatim: auth.user?.displayName ?? "")
                .font(.subheadline)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            PlanBadge(membership.plan)
        }
        .padding(.horizontal, DS.Spacing.l)
        .padding(.vertical, DS.Spacing.m)
        .accessibilityElement(children: .combine)
    }
}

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
        }
    }
}
