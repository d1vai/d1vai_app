import AuthenticationServices
import SwiftUI

/// Sign-in screen. Two choices up front: Apple and Google. Email, GitHub and Microsoft sit behind
/// "Other Sign-In Options"; email opens a sheet with its fields.
struct LoginView: View {
    private enum Sheet: String, Identifiable {
        case email, otherOptions
        var id: String { rawValue }
    }

    @Environment(AuthStore.self) private var auth
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isOnline) private var isOnline

    @State private var sheet: Sheet?
    @State private var isWorking = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: DS.Spacing.xl)
            header
            #if os(macOS)
            // A Mac window is wide and short: keep the buttons under the title as one centred
            // column instead of pinning them to the bottom edge like a phone screen.
            Spacer().frame(height: DS.Spacing.xxl + DS.Spacing.s)
            #else
            Spacer(minLength: DS.Spacing.xl)
            Spacer(minLength: 0)
            #endif
            VStack(spacing: DS.Spacing.l) {
                if auth.sessionExpired {
                    InlineBanner("Your session has expired. Please sign in again.", systemImage: "clock.badge.exclamationmark", tone: .warning)
                }
                if !isOnline {
                    InlineBanner("You're offline. Sign-in needs an internet connection.", systemImage: "wifi.slash", tone: .warning)
                }
                actions
                    .requiresOnline(true)
                    .environment(\.cloudAvailability, isOnline ? .available : .offline)
                #if os(macOS)
                if LocalWorkbench.isAvailable {
                    LocalOnlyOffer(isOnline: isOnline) {
                        environment.isLocalOnly = true
                        environment.router.selection = .workbench
                    }
                }
                #endif
                Text("By continuing you agree to the D1V Terms of Service and Privacy Policy.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            #if os(macOS)
            Spacer(minLength: DS.Spacing.xl)
            #endif
        }
        .frame(maxWidth: DS.readableWidth)
        .padding(.horizontal, DS.Spacing.xl)
        .padding(.bottom, DS.Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.groupedBackground)
        .disabled(isWorking)
        .overlay {
            #if os(macOS) && DIRECT_DISTRIBUTION
            if auth.browserSignIn != nil {
                BrowserSignInCard { openBrowser() } onCancel: { auth.cancelBrowserSignIn() }
            }
            #endif
            if isWorking {
                ProgressView()
                    .controlSize(.large)
                    .padding(DS.Spacing.xl)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
                    .accessibilityLabel(Text("Signing in…"))
            }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .email:
                EmailSignInSheet()
            case .otherOptions:
                OtherSignInOptionsSheet {
                    self.sheet = .email
                } onSelect: { provider in
                    self.sheet = nil
                    run { try await auth.signIn(with: provider) }
                }
            }
        }
        .errorAlert("Couldn't Sign In", message: $errorMessage)
        .onChange(of: auth.browserSignInError) { _, message in
            guard let message else { return }
            errorMessage = message
            auth.browserSignInError = nil
        }
        #if DEBUG
        .task {
            // `-demoRoute login-email` / `login-other` open a sheet directly, for screenshots.
            if DemoMode.isEnabled {
                DemoServer.shared.register(.post, "/api/user/verify-code") { _ in .null }
            }
            switch DemoMode.route {
            case "login-email": sheet = .email
            case "login-other": sheet = .otherOptions
            default: break
            }
        }
        #endif
    }

    // MARK: - Sections

    private var header: some View {
        VStack(spacing: DS.Spacing.l) {
            // The Orbit mark: Day artwork in light mode, Amber in dark mode (asset appearances).
            Image("BrandLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 96, height: 96)
                .accessibilityHidden(true)
            VStack(spacing: DS.Spacing.s) {
                Text("Sign in to D1V")
                    .font(.largeTitle.bold())
                    .multilineTextAlignment(.center)
                Text("Describe an idea. Ship a real app.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
    }

    private var actions: some View {
        VStack(spacing: DS.Spacing.m) {
            Button {
                #if os(macOS) && DIRECT_DISTRIBUTION
                openBrowser()
                #else
                run { try await auth.signInWithD1V() }
                #endif
            } label: {
                HStack(spacing: DS.Spacing.s) {
                    Image(systemName: "globe").accessibilityHidden(true)
                    Text("Continue with \("D1V")")
                }
            }
            .buttonStyle(LoginButtonStyle(kind: .primary))
            appleButton
            Button {
                run { try await auth.signIn(with: .google) }
            } label: {
                SignInLabel(.google)
            }
            .buttonStyle(LoginButtonStyle(kind: .secondary))

            Button {
                sheet = .otherOptions
            } label: {
                Text("Other Sign-In Options")
                    .font(.subheadline.weight(.medium))
                    .padding(.vertical, DS.Spacing.s)
                    .padding(.horizontal, DS.Spacing.m)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var appleButton: some View {
        #if os(iOS)
        SignInWithAppleButton(.continue) { request in
            AppleSignIn.configure(request)
        } onCompletion: { result in
            switch result {
            case .success(let authorization):
                run { try await auth.signInWithApple(AppleSignIn.request(from: authorization)) }
            case .failure(let error):
                if !AppleSignIn.isCancellation(error) { errorMessage = error.localizedDescription }
            }
        }
        .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
        .frame(height: LoginButtonStyle.height)
        .clipShape(Capsule())
        #else
        // macOS signs in with Apple through web OAuth, so this is a plain button in Apple's style.
        Button {
            run { try await auth.signIn(with: .apple) }
        } label: {
            SignInLabel(.apple)
        }
        .buttonStyle(LoginButtonStyle(kind: .apple))
        #endif
    }

    // MARK: - Actions

    #if os(macOS) && DIRECT_DISTRIBUTION
    /// The user's own browser, where they may already be signed in to d1v.ai.
    private func openBrowser() {
        NSWorkspace.shared.open(auth.beginBrowserSignIn())
    }
    #endif

    /// Runs a sign-in flow with the busy overlay and error handling.
    private func run(_ operation: @escaping () async throws -> Void) {
        guard !isWorking else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await operation()
            } catch {
                let apiError = error.asAPIError
                if !apiError.isCancelled { errorMessage = apiError.userMessage }
            }
        }
    }
}

/// Email, GitHub and Microsoft, shown only when asked for.
struct OtherSignInOptionsSheet: View {
    #if os(iOS)
    @Environment(\.dismiss) private var dismiss
    #endif
    let onEmail: () -> Void
    let onSelect: (OAuthProvider) -> Void

    var body: some View {
        #if os(macOS)
        SignInCard("Other Sign-In Options") { options }
        #else
        NavigationStack {
            VStack(spacing: 0) {
                options
                Spacer(minLength: 0)
            }
            .frame(maxWidth: DS.readableWidth)
            .padding(.horizontal, DS.Spacing.xl)
            .padding(.top, DS.Spacing.m)
            .frame(maxWidth: .infinity)
            .background(Color.groupedBackground)
            .navigationTitle("Other Sign-In Options")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.height(300)])
        .presentationDragIndicator(.visible)
        #endif
    }

    private var options: some View {
        VStack(spacing: DS.Spacing.m) {
            Button(action: onEmail) { SignInLabel(nil, aligned: true) }
            ForEach([OAuthProvider.github, .microsoft]) { provider in
                Button { onSelect(provider) } label: { SignInLabel(provider, aligned: true) }
            }
        }
        .buttonStyle(LoginButtonStyle(kind: .secondary))
    }
}

#if os(macOS)
/// The sheets of the sign-in screen on the Mac: a small card sized by its content. A navigation
/// title and a button bar would take more room than what they frame.
struct SignInCard<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: LocalizedStringKey
    let content: Content

    init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(spacing: DS.Spacing.l) {
            Text(title)
                .font(.title3.weight(.semibold))
                .padding(.bottom, DS.Spacing.xs)
            content
            Button(role: .cancel) {
                dismiss()
            } label: {
                Text("Cancel")
                    .font(.subheadline.weight(.medium))
                    .padding(.vertical, DS.Spacing.xs)
                    .padding(.horizontal, DS.Spacing.m)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .keyboardShortcut(.cancelAction)
        }
        .padding(DS.Spacing.xl)
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.groupedBackground)
    }
}
#endif

/// Logo and title of a sign-in button; no provider means email. The logos are the companies' own
/// marks, in their own colors (GitHub's is one color and follows the text).
struct SignInLabel: View {
    let provider: OAuthProvider?
    /// Puts the logo at the leading edge, so the logos of stacked buttons line up.
    let aligned: Bool

    init(_ provider: OAuthProvider?, aligned: Bool = false) {
        self.provider = provider
        self.aligned = aligned
    }

    var body: some View {
        if aligned {
            title
                .frame(maxWidth: .infinity)
                .overlay(alignment: .leading) { logo }
                .padding(.horizontal, DS.Spacing.l)
        } else {
            HStack(spacing: DS.Spacing.s) {
                logo
                title
            }
        }
    }

    private var title: Text {
        provider.map { Text("Continue with \($0.displayName)") } ?? Text("Continue with Email")
    }

    @ViewBuilder
    private var logo: some View {
        Group {
            switch provider {
            case .apple: Image(systemName: "apple.logo").resizable()
            case .google: Image("SignIn-google").resizable()
            case .github: Image("SignIn-github").resizable()
            case .microsoft: Image("SignIn-microsoft").resizable()
            case nil: Image(systemName: "envelope.fill").resizable()
            }
        }
        .scaledToFit()
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }
}

/// Full-width capsule buttons of the sign-in screens, the same height as the Apple button.
struct LoginButtonStyle: ButtonStyle {
    enum Kind {
        /// Accent fill: the one action that moves a form forward.
        case primary
        /// Quiet card fill with a hairline border.
        case secondary
        /// Black (white in dark mode), matching Sign in with Apple.
        case apple
    }

    #if os(iOS)
    static let height: CGFloat = 50
    #else
    static let height: CGFloat = 40
    #endif

    private static let shape = Capsule(style: .circular)

    var kind: Kind
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme

    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity)
            .frame(height: Self.height)
            .background(background, in: Self.shape)
            .overlay {
                if kind == .secondary {
                    Self.shape.strokeBorder(.primary.opacity(0.12))
                }
            }
            .overlay { Self.shape.fill(.primary.opacity(hovering && isEnabled ? 0.06 : 0)).allowsHitTesting(false) }
            .contentShape(Self.shape)
            .onHover { hovering = $0 }
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: hovering)
    }

    private var foreground: Color {
        switch kind {
        case .primary: return .white
        case .secondary: return .primary
        case .apple: return colorScheme == .dark ? .black : .white
        }
    }

    private var background: Color {
        switch kind {
        case .primary: return .accentColor
        // In dark mode the card color is the page's own: lift the button off it.
        case .secondary: return colorScheme == .dark ? .white.opacity(0.08) : .cardBackground
        case .apple: return colorScheme == .dark ? .white : .black
        }
    }
}

#if DEBUG
#Preview {
    LoginView().appEnvironment(.demo())
}
#endif

#if os(macOS)
/// Over the sign-in screen while the user confirms in the browser.
struct BrowserSignInCard: View {
    let onOpenAgain: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: DS.Spacing.l) {
            ProgressView().controlSize(.large)
            VStack(spacing: DS.Spacing.s) {
                Text("Finish Signing In in Your Browser").font(.title3.weight(.semibold))
                Text("Choose Open D1V on the page that opened. You come back here automatically.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)
            VStack(spacing: DS.Spacing.s) {
                Button("Open the Page Again", action: onOpenAgain)
                    .buttonStyle(LoginButtonStyle(kind: .secondary))
                Button("Cancel", role: .cancel, action: onCancel)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .padding(DS.Spacing.s)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(DS.Spacing.xl)
        .frame(width: 360)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).strokeBorder(.primary.opacity(0.08)) }
        .shadow(color: .black.opacity(0.18), radius: 24, y: 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.12))
        .transition(.opacity)
    }
}

/// Offered on the sign-in screen: use the local workbench without an account.
struct LocalOnlyOffer: View {
    var isOnline = true
    let action: () -> Void

    var body: some View {
        VStack(spacing: DS.Spacing.s) {
            Button(action: action) {
                Label("Use Local Workbench Without an Account", systemImage: "laptopcomputer")
            }
            .buttonStyle(LoginButtonStyle(kind: .secondary))
            Text(isOnline
                 ? "Sessions run on this Mac with local or LAN models only (for example Ollama or LM Studio). Sign in any time for D1V models and cloud projects."
                 : "Sessions run on this Mac with local or LAN models only (for example Ollama or LM Studio). Sign in when you're back online for D1V models and cloud projects.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
#endif
