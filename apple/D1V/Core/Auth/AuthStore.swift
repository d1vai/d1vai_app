import Foundation
import Observation

/// Owns the signed-in session: token (Keychain), current user, and every sign-in flow.
@MainActor
@Observable
public final class AuthStore {
    public enum Phase: Equatable, Sendable {
        /// Reading the stored session at launch.
        case restoring
        case signedOut
        case signedIn
    }

    public static let tokenKey = "auth_token"
    public static let defaultInviteCode = "D1VLAB"
    private static let cachedUserKey = "auth_user_cache"

    public private(set) var phase: Phase = .restoring
    public private(set) var user: User?
    /// Set when the server rejected the stored token; the login page shows a notice.
    public var sessionExpired = false

    public var isSignedIn: Bool { phase == .signedIn }

    /// The sign-in the user is finishing in the browser.
    public private(set) var browserSignIn: BrowserSignIn?
    /// Why the browser's answer did not sign the user in; it arrives as a link, not to a caller.
    public var browserSignInError: String?

    @ObservationIgnored private let api: APIClient
    @ObservationIgnored private let keychain: KeychainStoring
    @ObservationIgnored private let authService: AuthService
    @ObservationIgnored private let userService: UserService
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let persistsUser: Bool
    @ObservationIgnored private lazy var oauthSession = OAuthSession()
    @ObservationIgnored private var pendingProvider: OAuthProvider?

    public init(api: APIClient, keychain: KeychainStoring = KeychainStore(), defaults: UserDefaults = .standard, persistsUser: Bool = true) {
        self.api = api
        self.keychain = keychain
        self.defaults = defaults
        self.persistsUser = persistsUser
        self.authService = AuthService(api: api)
        self.userService = UserService(api: api)
        api.setUnauthorizedHandler { [weak self] in
            Task { @MainActor in self?.expireSession() }
        }
    }

    /// A store that starts signed in with the given user and token (demo mode, previews, tests).
    public convenience init(api: APIClient, signedInAs user: User, token: String) {
        self.init(api: api, keychain: InMemoryKeychain([AuthStore.tokenKey: token]), persistsUser: false)
        api.tokenBox.token = token
        self.user = user
        self.phase = .signedIn
    }

    // MARK: - Launch

    /// Restores the stored session. Shows cached user data immediately, then refreshes it.
    public func restore() async {
        guard phase == .restoring else { return }
        guard let token = APIClient.normalizedToken(keychain.string(for: AuthStore.tokenKey)) else {
            phase = .signedOut
            return
        }
        api.tokenBox.token = token
        if persistsUser, let data = defaults.data(forKey: AuthStore.cachedUserKey) {
            user = try? JSONDecoder().decode(User.self, from: data)
        }
        phase = .signedIn
        try? await refreshUser()
    }

    // MARK: - Sign-in flows

    public func sendVerificationCode(to email: String) async throws {
        try await authService.sendVerificationCode(email: email)
    }

    public func signIn(email: String, code: String) async throws {
        try await completeLogin(token: authService.login(email: email, code: code))
    }

    public func signIn(email: String, password: String) async throws {
        try await completeLogin(token: authService.login(email: email, password: password))
    }

    /// Native Sign in with Apple (iOS).
    public func signInWithApple(_ request: AppleLoginRequest) async throws {
        try await completeLogin(token: authService.appleLogin(request))
    }

    /// Web OAuth in a system authentication session.
    public func signIn(with provider: OAuthProvider) async throws {
        pendingProvider = provider
        defer { pendingProvider = nil }
        let start = try authService.oauthStartURL(provider: provider)
        let callback = try await oauthSession.authenticate(url: start)
        let code = try OAuthCallback.code(from: callback)
        try await completeLogin(token: authService.oauthExchange(provider: provider, code: code))
    }

    /// Starts "Continue with D1V" and returns the page to open. The answer comes back through
    /// `handleLoginCallback(_:)`.
    public func beginBrowserSignIn() -> URL {
        let request = BrowserSignIn()
        browserSignIn = request
        browserSignInError = nil
        return request.url(device: Self.deviceKind)
    }

    public func cancelBrowserSignIn() { browserSignIn = nil }

    /// "Continue with D1V" in the system's authentication session, which returns by itself.
    /// The App Store builds use this; App Review turns down a sign-in that leaves for the browser.
    public func signInWithD1V() async throws {
        let start = beginBrowserSignIn()
        defer { browserSignIn = nil }
        try await finishBrowserSignIn(oauthSession.authenticate(url: start))
    }

    /// Only the kind of device: its name can hold the user's own.
    private static var deviceKind: String {
        #if os(macOS)
        "Mac"
        #else
        "iPhone / iPad"
        #endif
    }

    private func finishBrowserSignIn(_ url: URL) async throws {
        guard let request = browserSignIn, request.matches(url) else { return }
        // A second copy of the same link finds nothing to answer.
        browserSignIn = nil
        let code = try OAuthCallback.code(from: url)
        try await completeLogin(token: authService.browserExchange(code: code, verifier: request.verifier))
    }

    /// Handles a `d1vai://login` deep link delivered outside the authentication session.
    /// Returns false when the URL is not a login callback this store can finish.
    @discardableResult
    public func handleLoginCallback(_ url: URL) async throws -> Bool {
        if BrowserSignIn.isCallback(url) {
            guard !isSignedIn, browserSignIn?.matches(url) == true else { return false }
            do {
                try await finishBrowserSignIn(url)
            } catch {
                browserSignInError = error.asAPIError.userMessage
                throw error
            }
            return true
        }
        guard OAuthCallback.isLoginCallback(url), !isSignedIn,
              let provider = OAuthCallback.provider(from: url) ?? pendingProvider else {
            return false
        }
        let code = try OAuthCallback.code(from: url)
        try await completeLogin(token: authService.oauthExchange(provider: provider, code: code))
        return true
    }

    // MARK: - Session

    public func refreshUser() async throws {
        let fresh = try await userService.info()
        guard phase == .signedIn else { return }
        user = fresh
        cacheUser()
    }

    /// Hears the token just before the user signs out (to withdraw this device elsewhere).
    @ObservationIgnored public var onSignOut: (@MainActor (String) -> Void)?

    /// Signing out only clears local state; the server keeps no session to revoke.
    public func signOut() {
        if isSignedIn, let token = api.tokenBox.token { onSignOut?(token) }
        clearSession()
        sessionExpired = false
    }

    private func completeLogin(token rawToken: String) async throws {
        guard let token = APIClient.normalizedToken(rawToken) else {
            throw APIError.decoding(message: "Empty token")
        }
        api.tokenBox.token = token
        do {
            var fresh = try await userService.info()
            if !fresh.hasReferralCode {
                // New accounts are attached to the default invitation. Best effort: a failure
                // here must not block sign-in.
                if (try? await userService.acceptInvitation(code: AuthStore.defaultInviteCode)) != nil {
                    fresh = (try? await userService.info()) ?? fresh
                }
            }
            try keychain.set(token, for: AuthStore.tokenKey)
            user = fresh
            cacheUser()
            sessionExpired = false
            phase = .signedIn
        } catch {
            if phase != .signedIn { api.tokenBox.token = nil }
            throw error
        }
    }

    private func expireSession() {
        guard phase == .signedIn else { return }
        clearSession()
        sessionExpired = true
    }

    private func clearSession() {
        api.tokenBox.token = nil
        keychain.remove(AuthStore.tokenKey)
        if persistsUser { defaults.removeObject(forKey: AuthStore.cachedUserKey) }
        user = nil
        phase = .signedOut
    }

    private func cacheUser() {
        guard persistsUser, let user, let data = try? JSONEncoder().encode(user) else { return }
        defaults.set(data, forKey: AuthStore.cachedUserKey)
    }
}
