import Foundation

/// Sign-in endpoints. Every login call returns the bearer token.
public struct AuthService: Sendable {
    private let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    private struct CodeLoginBody: Encodable {
        let email: String
        let verify_code: String
        let locale: String
        let client_language: String
    }

    private struct PasswordLoginBody: Encodable {
        let email: String
        let password: String
        let locale: String
        let client_language: String
    }

    private struct ExchangeBody: Encodable {
        let code: String
        let locale: String
        let client_language: String
    }

    private struct AppExchangeBody: Encodable {
        let code: String
        let code_verifier: String
        let locale: String
        let client_language: String
    }

    /// Trades the code d1v.ai handed back for a token.
    public func browserExchange(code: String, verifier: String) async throws -> String {
        let locale = AppLocale.languageTag
        return try await api.post("/api/auth/app/exchange",
                                  body: AppExchangeBody(code: code, code_verifier: verifier, locale: locale, client_language: locale))
    }

    /// Emails a one-time code. Parameters travel in the query string, with no body, like the web client.
    public func sendVerificationCode(email: String) async throws {
        try await api.send(.post, "/api/user/verify-code", query: ["email": email, "locale": AppLocale.languageTag])
    }

    public func login(email: String, code: String) async throws -> String {
        let locale = AppLocale.languageTag
        return try await api.post("/api/user/login", body: CodeLoginBody(email: email, verify_code: code, locale: locale, client_language: locale))
    }

    public func login(email: String, password: String) async throws -> String {
        let locale = AppLocale.languageTag
        return try await api.post("/api/user/login/password", body: PasswordLoginBody(email: email, password: password, locale: locale, client_language: locale))
    }

    public func appleLogin(_ request: AppleLoginRequest) async throws -> String {
        try await api.post("/api/oauth/apple/app-login", body: request)
    }

    /// The page to open in the authentication session for a web OAuth provider.
    public func oauthStartURL(provider: OAuthProvider, redirect: String = OAuthCallback.redirect) throws -> URL {
        let locale = AppLocale.languageTag
        return try api.url(for: "/api/oauth/\(provider.rawValue)/start", query: [
            "redirectTo": redirect,
            "locale": locale,
            "client_language": locale,
        ])
    }

    public func oauthExchange(provider: OAuthProvider, code: String) async throws -> String {
        let locale = AppLocale.languageTag
        return try await api.post("/api/oauth/\(provider.rawValue)/exchange", body: ExchangeBody(code: code, locale: locale, client_language: locale))
    }
}
