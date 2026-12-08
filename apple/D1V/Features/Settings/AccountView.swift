import SwiftUI

/// Account tab on iPhone: profile, plan summary, links to Plan & Usage and Settings, sign out.
/// Hosted in a navigation stack.
struct AccountView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(AppRouter.self) private var router

    init() {}

    var body: some View {
        // Minimal working version so the shell is usable; the Settings feature replaces this file.
        List {
            Section {
                LabeledContent("Signed in as") {
                    Text(verbatim: auth.user?.displayName ?? "")
                }
            }
            Section {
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
            }
            Section {
                Button("Sign Out", role: .destructive) { auth.signOut() }
            }
        }
        .navigationTitle("Account")
    }
}
