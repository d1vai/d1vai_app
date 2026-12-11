import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Account tab on iPhone: profile, plan summary, wallet, and every account and app setting.
/// Hosted in a navigation stack.
struct AccountView: View {
    init() {}

    var body: some View {
        AccountSettingsList()
            .navigationTitle("Account")
    }
}

/// The grouped list shared by the Account tab and, on iPhone and iPad, the Settings screen.
struct AccountSettingsList: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(AuthStore.self) private var auth
    @Environment(AppRouter.self) private var router
    @Environment(MembershipStore.self) private var membership

    @State private var balances: LoadingState<WalletBalances> = .idle
    @State private var confirmSignOut = false
    @State private var demoDestination: AccountDestination?

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    ProfileView()
                } label: {
                    AccountHeader(user: auth.user)
                }
            }

            Section {
                Button {
                    router.open(.plan)
                } label: {
                    planRow
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text("Opens Plan & Usage"))

                LabeledContent {
                    switch balances {
                    case .loaded(let value):
                        Text(verbatim: PlanFormat.usd(value.totalUSD)).monospacedDigit()
                    case .failed:
                        Text(verbatim: "—")
                    case .idle, .loading:
                        Text(verbatim: "$00.00").redacted(reason: .placeholder)
                    }
                } label: {
                    Label("Wallet balance", systemImage: "creditcard")
                }
            }

            Section {
                NavigationLink { APIKeysView() } label: { Label("API Keys", systemImage: "key") }
                NavigationLink { GitHubConnectionView() } label: { Label("Connected Accounts", systemImage: "link") }
                NavigationLink { InvitesView() } label: { Label("Invites", systemImage: "person.badge.plus") }
            }

            Section {
                AppearancePicker()
                LanguageRow()
            }

            Section {
                Link(destination: AppLinks.docs) {
                    Label("Help & Docs", systemImage: "questionmark.circle")
                }
                NavigationLink { AboutView() } label: { Label("About", systemImage: "info.circle") }
            }

            Section {
                Button("Sign Out", role: .destructive) { confirmSignOut = true }
            }
        }
        .formStyle(.grouped)
        .refreshableOnCommand { await load(force: true) }
        .task { await load(force: false) }
        .navigationDestination(item: $demoDestination) { destination in
            switch destination {
            case .profile, .delete: ProfileView()
            case .apiKeys: APIKeysView()
            case .gitHub: GitHubConnectionView()
            case .invites: InvitesView()
            case .about: AboutView()
            }
        }
        .confirmationDialog("Sign out of D1V?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) { auth.signOut() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var planRow: some View {
        HStack(spacing: DS.Spacing.m) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Plan & Usage")
                    if let current = membership.membership {
                        PlanFormat.sourceLine(for: current)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            } icon: {
                Image(systemName: AppRoute.plan.systemImage)
            }
            Spacer(minLength: DS.Spacing.s)
            PlanBadge(membership.plan)
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }

    private func load(force: Bool) async {
        #if DEBUG
        // `apikeys-new` opens the API keys screen, which then presents its own sheet.
        if demoDestination == nil, let route = DemoRoute.current,
           let destination = AccountDestination(rawValue: route) ?? AccountDestination(rawValue: String(route.prefix { $0 != "-" })),
           DemoRoute.once("account-destination") {
            demoDestination = destination
        }
        #endif
        if !force, balances.value != nil { return }
        if force {
            try? await auth.refreshUser()
            await membership.refresh()
        }
        do {
            balances = .loaded(try await environment.commerce.walletBalances())
        } catch {
            let apiError = error.asAPIError
            if !apiError.isCancelled, balances.value == nil { balances = .failed(apiError) }
        }
    }
}

/// Screens reachable from the account list; also the `-demoRoute` names that open them.
enum AccountDestination: String, Hashable {
    case profile, delete
    case apiKeys = "apikeys"
    case gitHub = "github"
    case invites, about
}

/// Avatar, name and email of the signed-in user.
struct AccountHeader: View {
    let user: User?

    var body: some View {
        HStack(spacing: DS.Spacing.m) {
            UserAvatar(url: user?.picture ?? "", name: user?.displayName ?? "", size: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: user?.displayName ?? "")
                    .font(.headline)
                    .lineLimit(1)
                if let email = user?.email, !email.isEmpty, email != user?.displayName {
                    Text(verbatim: email)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .padding(.vertical, DS.Spacing.xs)
        .accessibilityElement(children: .combine)
    }
}

/// Round profile picture, or the first letter of the name on a tinted circle.
struct UserAvatar: View {
    let url: String
    let name: String
    var size: CGFloat = 40

    var body: some View {
        Group {
            if let url = URL(string: url), url.scheme?.hasPrefix("http") == true {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        initials
                    }
                }
            } else {
                initials
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }

    private var initials: some View {
        ZStack {
            Circle().fill(Color.accentColor.opacity(0.18))
            Text(verbatim: String(name.trimmingCharacters(in: CharacterSet(charactersIn: "#@ ")).prefix(1)).uppercased())
                .font(.system(size: size * 0.42, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.accentColor)
        }
    }
}

/// Light / dark / system appearance.
struct AppearancePicker: View {
    @AppStorage(AppAppearance.storageKey) private var appearance = AppAppearance.system.rawValue

    var body: some View {
        Picker(selection: $appearance) {
            ForEach(AppAppearance.allCases) { option in
                Text(option.title).tag(option.rawValue)
            }
        } label: {
            Label("Appearance", systemImage: "circle.lefthalf.filled")
        }
    }
}

/// The app's language. On the Mac it is picked here and applied by reopening the app; on iOS the
/// row opens the system's per-app language setting, which is where that choice lives.
struct LanguageRow: View {
    @Environment(\.openURL) private var openURL
    #if os(macOS)
    @State private var selection = AppLanguage.override ?? AppLanguage.system
    @State private var confirmRelaunch = false
    #endif

    var body: some View {
        #if os(macOS)
        Picker(selection: $selection) {
            Text("System Default").tag(AppLanguage.system)
            Divider()
            ForEach(AppLanguage.available, id: \.self) { code in
                // Each language under its own name, so it can be found whatever the current one is.
                Text(verbatim: AppLanguage.name(of: code)).tag(code)
            }
        } label: {
            Label("Language", systemImage: "globe")
        }
        .onChange(of: selection) { _, code in
            guard code != (AppLanguage.override ?? AppLanguage.system) else { return }
            AppLanguage.override = code == AppLanguage.system ? nil : code
            confirmRelaunch = true
        }
        .alert("Reopen D1V to change the language?", isPresented: $confirmRelaunch) {
            Button("Reopen Now") { AppLanguage.relaunch() }
            Button("Later", role: .cancel) {}
        } message: {
            Text("The new language is used the next time D1V opens. Local sessions keep running in the background.")
        }
        #else
        Button {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        } label: {
            HStack {
                Label("Language", systemImage: "globe")
                Spacer()
                Text(verbatim: currentLanguage)
                    .foregroundStyle(.secondary)
                Image(systemName: "arrow.up.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text("Opens system settings"))
        #endif
    }

    private var currentLanguage: String {
        let tag = AppLocale.languageTag
        return Locale.current.localizedString(forIdentifier: tag)?.localizedCapitalized ?? tag
    }
}

/// Version and legal links.
struct AboutView: View {
    var body: some View {
        Form {
            Section {
                VStack(spacing: DS.Spacing.s) {
                    Image("BrandLogo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 64, height: 64)
                        // The artwork has an opaque white background: round it like an app icon so
                        // it doesn't sit on a dark card as a hard white square.
                        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(.quaternary) }
                        .accessibilityHidden(true)
                    Text(verbatim: "D1V")
                        .font(.title2.weight(.bold))
                    Text("Version \(AboutView.version)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, DS.Spacing.s)
            }
            Section {
                Link(destination: AppLinks.docs) { Label("Help & Docs", systemImage: "book") }
                Link(destination: AppLinks.support) { Label("Contact Support", systemImage: "envelope") }
            }
            Section {
                Link(destination: AppLinks.termsOfUse) { Label("Terms of Use", systemImage: "doc.text") }
                Link(destination: AppLinks.privacyPolicy) { Label("Privacy Policy", systemImage: "hand.raised") }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("About")
        .inlineNavigationTitle()
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? ""
        let build = info?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? short : "\(short) (\(build))"
    }
}

#if DEBUG
#Preview {
    NavigationStack { AccountView() }
        .appEnvironment(.demo())
}
#endif
