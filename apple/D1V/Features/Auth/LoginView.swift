import AuthenticationServices
import SwiftUI

/// Sign-in screen: Apple first, then Google / GitHub / Microsoft, then email with a code or password.
struct LoginView: View {
    private enum EmailMode: Hashable {
        case code, password
    }

    private enum Field: Hashable {
        case email, code, password
    }

    @Environment(AuthStore.self) private var auth
    @Environment(\.colorScheme) private var colorScheme

    @State private var mode: EmailMode = .code
    @State private var email = ""
    @State private var code = ""
    @State private var password = ""
    @State private var isWorking = false
    @State private var isSendingCode = false
    @State private var codeSentTo: String?
    @State private var resendAvailableAt: Date?
    @State private var errorMessage: String?
    @FocusState private var focus: Field?

    var body: some View {
        ScrollView {
            VStack(spacing: DS.Spacing.xl) {
                header
                if auth.sessionExpired {
                    InlineBanner("Your session has expired. Please sign in again.", systemImage: "clock.badge.exclamationmark", tone: .warning)
                }
                providerButtons
                divider
                emailForm
                Text("By continuing you agree to the D1V Terms of Service and Privacy Policy.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: DS.readableWidth)
            .padding(.horizontal, DS.Spacing.xl)
            .padding(.vertical, DS.Spacing.xxl)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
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
        .errorAlert("Couldn't Sign In", message: $errorMessage)
    }

    // MARK: - Sections

    private var header: some View {
        VStack(spacing: DS.Spacing.m) {
            Image("BrandLogo")
                .resizable()
                .frame(width: 84, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                .accessibilityHidden(true)
            Text("Sign in to D1V")
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
            Text("Describe an idea. Ship a real app.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private var providerButtons: some View {
        VStack(spacing: DS.Spacing.m) {
            appleButton
            ForEach([OAuthProvider.google, .github, .microsoft]) { provider in
                Button {
                    run { try await auth.signIn(with: provider) }
                } label: {
                    HStack(spacing: DS.Spacing.s) {
                        Image(systemName: Self.symbol(for: provider))
                            .frame(width: 22)
                        Text("Continue with \(provider.displayName)")
                    }
                    .font(.body.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .tint(.primary)
            }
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
        .frame(height: 50)
        .clipShape(Capsule())
        #else
        // macOS signs in with Apple through web OAuth, so this is a plain button in Apple's style.
        Button {
            run { try await auth.signIn(with: .apple) }
        } label: {
            HStack(spacing: DS.Spacing.s) {
                Image(systemName: "apple.logo")
                Text("Continue with \(OAuthProvider.apple.displayName)")
            }
            .font(.body.weight(.medium))
            .frame(maxWidth: .infinity)
            .frame(height: 30)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(colorScheme == .dark ? .white : .black)
        .foregroundStyle(colorScheme == .dark ? .black : .white)
        #endif
    }

    private var divider: some View {
        HStack(spacing: DS.Spacing.m) {
            VStack { Divider() }
            Text("or")
                .font(.footnote)
                .foregroundStyle(.secondary)
            VStack { Divider() }
        }
        .accessibilityHidden(true)
    }

    private var emailForm: some View {
        VStack(spacing: DS.Spacing.m) {
            Picker("Sign-in method", selection: $mode) {
                Text("Email Code").tag(EmailMode.code)
                Text("Password").tag(EmailMode.password)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            TextField("Email", text: $email)
                .textContentType(.username)
                #if os(iOS)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
                .focused($focus, equals: .email)
                .submitLabel(.next)
                .onSubmit { focus = mode == .code ? .code : .password }
                .modifier(LoginFieldStyle())

            switch mode {
            case .code:
                HStack(spacing: DS.Spacing.s) {
                    TextField("Verification code", text: $code)
                        .textContentType(.oneTimeCode)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                        .focused($focus, equals: .code)
                        .onSubmit(submit)
                        .modifier(LoginFieldStyle())
                    sendCodeButton
                }
                if let codeSentTo {
                    Text("We sent a code to \(codeSentTo).")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            case .password:
                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .focused($focus, equals: .password)
                    .submitLabel(.go)
                    .onSubmit(submit)
                    .modifier(LoginFieldStyle())
            }

            Button(action: submit) {
                Text("Sign In")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!canSubmit)
        }
    }

    private var sendCodeButton: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = Int((resendAvailableAt?.timeIntervalSince(context.date) ?? 0).rounded(.up))
            Button {
                sendCode()
            } label: {
                Group {
                    if isSendingCode {
                        ProgressView().controlSize(.small)
                    } else if remaining > 0 {
                        Text("Resend in \(remaining)s").monospacedDigit()
                    } else {
                        Text(codeSentTo == nil ? "Send Code" : "Resend")
                    }
                }
                .frame(minWidth: 84)
                .frame(height: 30)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(!isEmailValid || isSendingCode || remaining > 0)
        }
    }

    // MARK: - Actions

    private var trimmedEmail: String {
        email.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isEmailValid: Bool {
        let parts = trimmedEmail.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".") && !parts[1].hasSuffix(".")
    }

    private var canSubmit: Bool {
        guard isEmailValid else { return false }
        switch mode {
        case .code: return code.trimmingCharacters(in: .whitespaces).count >= 4
        case .password: return !password.isEmpty
        }
    }

    private func submit() {
        guard canSubmit else { return }
        focus = nil
        let email = trimmedEmail
        switch mode {
        case .code:
            let code = code.trimmingCharacters(in: .whitespaces)
            run { try await auth.signIn(email: email, code: code) }
        case .password:
            let password = password
            run { try await auth.signIn(email: email, password: password) }
        }
    }

    private func sendCode() {
        guard isEmailValid, !isSendingCode else { return }
        let email = trimmedEmail
        isSendingCode = true
        Task {
            defer { isSendingCode = false }
            do {
                try await auth.sendVerificationCode(to: email)
                codeSentTo = email
                resendAvailableAt = Date().addingTimeInterval(60)
                focus = .code
            } catch {
                present(error)
            }
        }
    }

    /// Runs a sign-in flow with the busy overlay and error handling.
    private func run(_ operation: @escaping () async throws -> Void) {
        guard !isWorking else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await operation()
            } catch {
                present(error)
            }
        }
    }

    private func present(_ error: Error) {
        let apiError = error.asAPIError
        guard !apiError.isCancelled else { return }
        errorMessage = apiError.userMessage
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

/// Filled, rounded text field matching large bordered buttons.
private struct LoginFieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .padding(.horizontal, DS.Spacing.m)
            .frame(minHeight: 46)
            .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
                    .strokeBorder(.quaternary)
            }
    }
}

#if DEBUG
#Preview {
    LoginView().appEnvironment(.demo())
}
#endif
