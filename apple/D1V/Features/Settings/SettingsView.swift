import SwiftUI

/// App settings. Sidebar destination on iPad / Mac, sheet on iPhone; hosted in a navigation stack.
/// On the Mac it is also the content of the Settings window (⌘,), so it is laid out as tabs that
/// fit a narrow window and never push.
struct SettingsView: View {
    init() {}

    var body: some View {
        #if os(macOS)
        MacSettingsTabs()
            .navigationTitle("Settings")
        #else
        AccountSettingsList()
            .navigationTitle("Settings")
        #endif
    }
}

#if os(macOS)
/// The Mac settings: a sidebar of sections, as in System Settings, and the chosen page beside it.
/// The same view fills the Settings window (⌘,) and the main window's Settings destination.
private struct MacSettingsTabs: View {
    fileprivate enum Tab: String, Hashable, CaseIterable {
        case general, profile, apiKeys = "apikeys", gitHub = "github", invites, localWorkbench = "local",
             providers, remote, about

        var title: LocalizedStringKey {
            switch self {
            case .general: "General"
            case .profile: "Profile"
            case .apiKeys: "API Keys"
            case .gitHub: "Connected Accounts"
            case .invites: "Invites"
            case .localWorkbench: "Local Workbench"
            case .providers: "Model Providers"
            case .remote: "Cloud Computer"
            case .about: "About"
            }
        }

        /// Pages that need the D1V server and an account. Offline they are dimmed and cannot be
        /// picked; General (language, appearance), the local pages and About always work.
        var requiresCloud: Bool {
            switch self {
            case .profile, .apiKeys, .gitHub, .invites: true
            case .general, .localWorkbench, .providers, .remote, .about: false
            }
        }

        /// Outline symbols, drawn by the sidebar in the accent color like Finder's.
        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .profile: "person.crop.circle"
            case .apiKeys: "key"
            case .gitHub: "link"
            case .invites: "person.badge.plus"
            case .localWorkbench: "laptopcomputer"
            case .providers: "cpu"
            case .remote: "macbook.and.iphone"
            case .about: "info.circle"
            }
        }
    }

    /// Remembered, and set by "Add Model Provider…" in the model menu before it opens Settings.
    @AppStorage(SettingsTabRequest.key) private var tab: Tab = .general
    @Environment(\.cloudAvailability) private var cloudAvailability
    @Environment(AppEnvironment.self) private var environment

    /// False in builds without the local workbench and with a daemon that predates it.
    private var offersCloudComputer: Bool {
        LocalWorkbench.isAvailable && environment.localAgent.remote.isSupported
    }

    /// The stored tab, or General when it is not offered in this build or needs the
    /// connection that is not there.
    private var shown: Tab {
        if !LocalWorkbench.isAvailable, tab == .localWorkbench || tab == .providers { return .general }
        if tab == .remote, !offersCloudComputer { return .general }
        if gate(tab).isBlocked { return .general }
        return tab
    }

    private func gate(_ tab: Tab) -> OnlineGate {
        OnlineGate.make(requiresCloud: tab.requiresCloud, availability: cloudAvailability)
    }

    var body: some View {
        HStack(spacing: 0) {
            List(selection: Binding<Tab?>(get: { shown }, set: { if let new = $0, !gate(new).isBlocked { tab = new } })) {
                Section {
                    row(.general)
                    row(.profile)
                }
                Section("Developer") {
                    row(.apiKeys)
                    row(.gitHub)
                    row(.invites)
                }
                if LocalWorkbench.isAvailable {
                    Section("This Mac") {
                        row(.localWorkbench)
                        row(.providers)
                        if offersCloudComputer { row(.remote) }
                    }
                }
                Section {
                    row(.about)
                }
            }
            .listStyle(.sidebar)
            .frame(width: 216)

            Divider()

            page(shown)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id(shown)
        }
        .navigationSubtitle(Text(shown.title))
        .frame(minWidth: 720, minHeight: 460)
        .onAppear {
            #if DEBUG
            if let route = DemoRoute.current {
                let aliases = ["delete": "profile", "apikeys-new": "apikeys"]
                tab = Tab(rawValue: aliases[route] ?? route) ?? tab
            }
            #endif
        }
    }

    private func row(_ tab: Tab) -> some View {
        Label(tab.title, systemImage: tab.symbol)
            .frame(maxWidth: .infinity, alignment: .leading)
            .requiresOnline(tab.requiresCloud)
            .selectionDisabled(gate(tab).isBlocked)
            .tag(tab)
    }

    @ViewBuilder
    private func page(_ tab: Tab) -> some View {
        switch tab {
        case .general: GeneralSettingsView()
        case .profile: ProfileView()
        case .apiKeys: APIKeysView()
        case .gitHub: GitHubConnectionView()
        case .invites: InvitesView()
        case .localWorkbench: LocalWorkbenchSettingsView()
        case .providers: ProvidersSettingsView()
        case .remote: CloudComputerSettingsView(remote: environment.localAgent.remote)
        case .about: AboutView()
        }
    }
}

/// Opens Settings on a given tab.
enum SettingsTabRequest {
    static let key = "settings.selectedTab"

    /// Settings > Model Providers.
    static func providers() {
        UserDefaults.standard.set(MacSettingsTabs.Tab.providers.rawValue, forKey: key)
    }

    /// Settings > Cloud Computer.
    static func cloudComputer() {
        UserDefaults.standard.set(MacSettingsTabs.Tab.remote.rawValue, forKey: key)
    }
}

/// First tab of the Mac settings: who is signed in, the plan, appearance and language.
private struct GeneralSettingsView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(AppRouter.self) private var router
    @Environment(MembershipStore.self) private var membership
    @Environment(AppEnvironment.self) private var environment

    @State private var confirmSignOut = false

    var body: some View {
        Form {
            if auth.isSignedIn {
                accountSection
            } else {
                Section {
                    LocalOnlyFooter()
                } footer: {
                    Text("Without an account, sessions use the local and LAN models you add under Model Providers.")
                }
            }
            Section {
                AppearancePicker()
                LanguageRow()
            }
            Section {
                Link(destination: AppLinks.docs) {
                    Label("Help & Docs", systemImage: "questionmark.circle")
                }
                .requiresOnline(true)
                .environment(\.cloudAvailability, environment.connectivity.isOnline ? .available : .offline)
                if auth.isSignedIn {
                    Button("Sign Out", role: .destructive) { confirmSignOut = true }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Sign out of D1V?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) { auth.signOut() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var accountSection: some View {
        Section {
            AccountHeader(user: auth.user)
            LabeledContent {
                HStack(spacing: DS.Spacing.s) {
                    PlanBadge(membership.plan)
                    Button("Plan & Usage") { router.open(.plan) }
                        .requiresOnline()
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Plan")
                    if let current = membership.membership {
                        PlanFormat.sourceLine(for: current)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
#endif

#if DEBUG
#Preview {
    NavigationStack { SettingsView() }
        .appEnvironment(.demo())
}
#endif
