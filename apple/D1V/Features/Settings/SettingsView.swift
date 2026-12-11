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
private struct MacSettingsTabs: View {
    fileprivate enum Tab: String, Hashable {
        case general, profile, apiKeys = "apikeys", gitHub = "github", invites, localWorkbench = "local",
             providers, about
    }

    /// Remembered, and set by "Add Model Provider…" in the model menu before it opens Settings.
    @AppStorage(SettingsTabRequest.key) private var tab: Tab = .general

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(Tab.general)
            ProfileView()
                .tabItem { Label("Profile", systemImage: "person.crop.circle") }
                .tag(Tab.profile)
            APIKeysView()
                .tabItem { Label("API Keys", systemImage: "key") }
                .tag(Tab.apiKeys)
            GitHubConnectionView()
                .tabItem { Label("Connected Accounts", systemImage: "link") }
                .tag(Tab.gitHub)
            InvitesView()
                .tabItem { Label("Invites", systemImage: "person.badge.plus") }
                .tag(Tab.invites)
            if LocalWorkbench.isAvailable {
                LocalWorkbenchSettingsView()
                    .tabItem { Label("Local Workbench", systemImage: "laptopcomputer") }
                    .tag(Tab.localWorkbench)
                ProvidersSettingsView()
                    .tabItem { Label("Model Providers", systemImage: "cpu") }
                    .tag(Tab.providers)
            }
            AboutView()
                .tabItem { Label("About", systemImage: "info.circle") }
                .tag(Tab.about)
        }
        .frame(minWidth: 500, minHeight: 380)
        .onAppear {
            #if DEBUG
            if let route = DemoRoute.current {
                let aliases = ["delete": "profile", "apikeys-new": "apikeys"]
                tab = Tab(rawValue: aliases[route] ?? route) ?? tab
            }
            #endif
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
}

/// First tab of the Mac settings: who is signed in, the plan, appearance and language.
private struct GeneralSettingsView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(AppRouter.self) private var router
    @Environment(MembershipStore.self) private var membership

    @State private var confirmSignOut = false

    var body: some View {
        Form {
            Section {
                AccountHeader(user: auth.user)
                LabeledContent {
                    HStack(spacing: DS.Spacing.s) {
                        PlanBadge(membership.plan)
                        Button("Plan & Usage") { router.open(.plan) }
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
            Section {
                AppearancePicker()
                LanguageRow()
            }
            Section {
                Link(destination: AppLinks.docs) {
                    Label("Help & Docs", systemImage: "questionmark.circle")
                }
                Button("Sign Out", role: .destructive) { confirmSignOut = true }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Sign out of D1V?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) { auth.signOut() }
            Button("Cancel", role: .cancel) {}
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
