import AuthenticationServices
import Foundation
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Web OAuth providers. Apple uses this flow on macOS only; iOS uses the native sheet.
public enum OAuthProvider: String, CaseIterable, Identifiable, Sendable {
    case google, github, microsoft, apple

    public var id: String { rawValue }

    /// Brand name; not translated.
    public var displayName: String {
        switch self {
        case .google: return "Google"
        case .github: return "GitHub"
        case .microsoft: return "Microsoft"
        case .apple: return "Apple"
        }
    }
}

/// Parsing of the `d1vai://login?code=…` callback.
public enum OAuthCallback {
    public static let scheme = "d1vai"
    public static let redirect = "d1vai://login"

    public static func isLoginCallback(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == scheme else { return false }
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return url.host?.lowercased() == "login" || path == "login"
    }

    /// The authorization code, or the error the provider reported.
    public static func code(from url: URL) throws -> String {
        guard isLoginCallback(url) else { throw APIError.invalidURL }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? {
            let found = items.first { $0.name == name }?.value?.trimmingCharacters(in: .whitespaces)
            return (found ?? "").isEmpty ? nil : found
        }
        if let failure = value("oauth_error") ?? value("error") {
            throw APIError.business(code: -1, message: value("error_description") ?? failure)
        }
        guard let code = value("code") else {
            throw APIError.business(code: -1, message: String(localized: "Sign-in didn't return an authorization code."))
        }
        return code
    }

    /// The provider named in the callback, when present.
    public static func provider(from url: URL) -> OAuthProvider? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return items.first { $0.name == "provider" }?.value.flatMap { OAuthProvider(rawValue: $0.lowercased()) }
    }
}

/// Runs a web sign-in with `ASWebAuthenticationSession` and returns the callback URL.
@MainActor
public final class OAuthSession: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    public func authenticate(url: URL, callbackScheme: String = OAuthCallback.scheme) async throws -> URL {
        session?.cancel()
        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { callback, error in
                if let callback {
                    continuation.resume(returning: callback)
                } else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                    continuation.resume(throwing: APIError.cancelled)
                } else {
                    continuation.resume(throwing: APIError.transport(message: error?.localizedDescription ?? ""))
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.session = session
            session.start()
        }
    }

    public nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            #if os(iOS)
            let windows = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
            return windows.first(where: \.isKeyWindow) ?? windows.first ?? ASPresentationAnchor()
            #else
            return NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first ?? ASPresentationAnchor()
            #endif
        }
    }
}
