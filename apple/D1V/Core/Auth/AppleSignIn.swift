import AuthenticationServices
import Foundation

/// Body of `POST /api/oauth/apple/app-login`.
public struct AppleLoginRequest: Encodable, Equatable, Sendable {
    public var identityToken: String
    public var authorizationCode: String
    public var userIdentifier: String
    public var email: String
    public var givenName: String
    public var familyName: String
    public var locale: String

    private enum CodingKeys: String, CodingKey {
        case identityToken = "identity_token"
        case authorizationCode = "authorization_code"
        case userIdentifier = "user_identifier"
        case email
        case givenName = "given_name"
        case familyName = "family_name"
        case locale
    }
}

/// Helpers for the native Sign in with Apple sheet (iOS). macOS signs in with Apple through web OAuth.
public enum AppleSignIn {
    /// True where the native sheet is used.
    public static var usesNativeFlow: Bool {
        #if os(iOS)
        return true
        #else
        return false
        #endif
    }

    public static func configure(_ request: ASAuthorizationAppleIDRequest) {
        request.requestedScopes = [.email, .fullName]
    }

    public static func request(from authorization: ASAuthorization) throws -> AppleLoginRequest {
        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let tokenData = credential.identityToken,
              let token = String(data: tokenData, encoding: .utf8), !token.isEmpty else {
            throw APIError.business(code: -1, message: String(localized: "Apple didn't return a sign-in token. Please try again."))
        }
        let code = credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return AppleLoginRequest(
            identityToken: token,
            authorizationCode: code,
            userIdentifier: credential.user,
            email: credential.email ?? "",
            givenName: credential.fullName?.givenName ?? "",
            familyName: credential.fullName?.familyName ?? "",
            locale: AppLocale.languageTag
        )
    }

    /// True when the user dismissed the sheet; not worth an error message.
    public static func isCancellation(_ error: Error) -> Bool {
        (error as? ASAuthorizationError)?.code == .canceled
    }
}
