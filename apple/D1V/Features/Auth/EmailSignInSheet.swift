import SwiftUI

/// Email sign-in, one question per step: the address, then the code we emailed.
/// A password can be used instead of the code.
struct EmailSignInSheet: View {
    private enum Step: Hashable {
        case email, code, password
    }

    private enum Field: Hashable {
        case email, code, password
    }

    @Environment(AuthStore.self) private var auth
    @Environment(\.dismiss) private var dismiss

    @State private var step: Step = .email
    @State private var email = ""
    @State private var code = ""
    @State private var password = ""
    @State private var isWorking = false
    @State private var resendAvailableAt: Date?
    @State private var errorMessage: String?
    @FocusState private var focus: Field?

    var body: some View {
        container
            .disabled(isWorking)
            .interactiveDismissDisabled(isWorking)
            .errorAlert("Couldn't Sign In", message: $errorMessage)
            .onAppear { focus = .email }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.l) {
            switch step {
            case .email: emailStep
            case .code: codeStep
            case .password: passwordStep
            }
        }
    }

    @ViewBuilder
    private var container: some View {
        #if os(macOS)
        SignInCard("Sign In with Email") { steps }
        #else
        NavigationStack {
            ScrollView {
                steps
                .frame(maxWidth: DS.readableWidth)
                .padding(.horizontal, DS.Spacing.xl)
                .padding(.vertical, DS.Spacing.l)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.groupedBackground)
            .navigationTitle("Sign In with Email")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
    }

    // MARK: - Steps

    @ViewBuilder
    private var emailStep: some View {
        Text("We'll email you a code to sign in.")
            .foregroundStyle(.secondary)
        emailField
            .submitLabel(.continue)
            .onSubmit(sendCode)
        primaryButton("Continue", enabled: isEmailValid, action: sendCode)
        switchButton("Use Password Instead") { show(.password) }
    }

    @ViewBuilder
    private var codeStep: some View {
        Text("We sent a code to \(trimmedEmail).")
            .foregroundStyle(.secondary)
        TextField("Verification code", text: $code)
            .textContentType(.oneTimeCode)
            #if os(iOS)
            .keyboardType(.numberPad)
            #endif
            .font(.title2.monospacedDigit().weight(.semibold))
            .multilineTextAlignment(.center)
            .focused($focus, equals: .code)
            .onSubmit(submit)
            .modifier(LoginFieldStyle())
        primaryButton("Sign In", enabled: canSubmit, action: submit)
        HStack {
            Button("Change Email") { show(.email) }
            Spacer()
            resendButton
        }
        .font(.subheadline.weight(.medium))
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
    }

    @ViewBuilder
    private var passwordStep: some View {
        emailField
            .submitLabel(.next)
            .onSubmit { focus = .password }
        SecureField("Password", text: $password)
            .textContentType(.password)
            .focused($focus, equals: .password)
            .submitLabel(.go)
            .onSubmit(submit)
            .modifier(LoginFieldStyle())
        primaryButton("Sign In", enabled: canSubmit, action: submit)
        switchButton("Use Email Code Instead") { show(.email) }
    }

    // MARK: - Pieces

    private var emailField: some View {
        TextField("Email", text: $email)
            .textContentType(.username)
            #if os(iOS)
            .keyboardType(.emailAddress)
            .textInputAutocapitalization(.never)
            #endif
            .autocorrectionDisabled()
            .focused($focus, equals: .email)
            .modifier(LoginFieldStyle())
    }

    private func primaryButton(_ title: LocalizedStringKey, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if isWorking {
                ProgressView()
                    .tint(.white)
                    .accessibilityLabel(Text("Signing in…"))
            } else {
                Text(title)
            }
        }
        .buttonStyle(LoginButtonStyle(kind: .primary))
        .disabled(!enabled)
    }

    private func switchButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.subheadline.weight(.medium))
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
            .frame(maxWidth: .infinity)
            .padding(.vertical, DS.Spacing.xs)
            .contentShape(Rectangle())
    }

    private var resendButton: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = Int((resendAvailableAt?.timeIntervalSince(context.date) ?? 0).rounded(.up))
            if remaining > 0 {
                Text("Resend in \(remaining)s")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            } else {
                Button("Resend", action: sendCode)
            }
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
        switch step {
        case .email: return false
        case .code: return code.trimmingCharacters(in: .whitespaces).count >= 4
        case .password: return !password.isEmpty
        }
    }

    private func show(_ next: Step) {
        withAnimation(.snappy(duration: 0.2)) { step = next }
        switch next {
        case .email: focus = .email
        case .code: focus = .code
        case .password: focus = trimmedEmail.isEmpty ? .email : .password
        }
    }

    private func sendCode() {
        guard isEmailValid else { return }
        let email = trimmedEmail
        run {
            try await auth.sendVerificationCode(to: email)
            code = ""
            resendAvailableAt = Date().addingTimeInterval(60)
            show(.code)
        }
    }

    private func submit() {
        guard canSubmit else { return }
        let email = trimmedEmail
        switch step {
        case .email:
            break
        case .code:
            let code = code.trimmingCharacters(in: .whitespaces)
            run { try await auth.signIn(email: email, code: code) }
        case .password:
            let password = password
            run { try await auth.signIn(email: email, password: password) }
        }
    }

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

/// Filled, rounded text field matching the sign-in buttons.
private struct LoginFieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .padding(.horizontal, DS.Spacing.l)
            .frame(minHeight: LoginButtonStyle.height)
            .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                    .strokeBorder(.quaternary)
            }
    }
}

#if DEBUG
#Preview {
    EmailSignInSheet().appEnvironment(.demo())
}
#endif
