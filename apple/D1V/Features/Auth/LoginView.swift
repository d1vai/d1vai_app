import AuthenticationServices
import SwiftUI

/// Sign-in screen. Two choices up front: Apple and email (which opens a sheet with the fields).
/// Google, GitHub and Microsoft sit behind "Other Sign-In Options".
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
                OtherSignInOptionsSheet { provider in
                    self.sheet = nil
                    run { try await auth.signIn(with: provider) }
                }
            }
        }
        .errorAlert("Couldn't Sign In", message: $errorMessage)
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
            appleButton
            Button {
                sheet = .email
            } label: {
                Label("Continue with Email", systemImage: "envelope.fill")
            }
            .buttonStyle(LoginButtonStyle(kind: .secondary))

            Button("Other Sign-In Options") {
                sheet = .otherOptions
            }
            .font(.subheadline.weight(.medium))
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
            .padding(.vertical, DS.Spacing.s)
            .contentShape(Rectangle())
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
            Label("Continue with \(OAuthProvider.apple.displayName)", systemImage: "apple.logo")
        }
        .buttonStyle(LoginButtonStyle(kind: .apple))
        #endif
    }

    // MARK: - Actions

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

/// Google, GitHub and Microsoft, shown only when asked for.
private struct OtherSignInOptionsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onSelect: (OAuthProvider) -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: DS.Spacing.m) {
                ForEach([OAuthProvider.google, .github, .microsoft]) { provider in
                    Button {
                        onSelect(provider)
                    } label: {
                        Label("Continue with \(provider.displayName)", systemImage: Self.symbol(for: provider))
                    }
                    .buttonStyle(LoginButtonStyle(kind: .secondary))
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: DS.readableWidth)
            .padding(.horizontal, DS.Spacing.xl)
            .padding(.top, DS.Spacing.m)
            .frame(maxWidth: .infinity)
            .background(Color.groupedBackground)
            .navigationTitle("Other Sign-In Options")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.height(300)])
        .presentationDragIndicator(.visible)
        #if os(macOS)
        .frame(width: 400, height: 280)
        #endif
    }

    private static func symbol(for provider: OAuthProvider) -> String {
        switch provider {
        case .google: return "g.circle.fill"
        case .github: return "chevron.left.forwardslash.chevron.right"
        case .microsoft: return "square.grid.2x2.fill"
        case .apple: return "apple.logo"
        }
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

    var kind: Kind
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity)
            .frame(height: Self.height)
            .background(background, in: Capsule())
            .overlay {
                if kind == .secondary {
                    Capsule().strokeBorder(.quaternary)
                }
            }
            .contentShape(Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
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
        case .secondary: return .cardBackground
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
