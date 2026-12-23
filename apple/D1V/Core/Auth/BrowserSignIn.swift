import CryptoKit
import Foundation

/// "Continue with D1V": the user confirms on d1v.ai in the browser, where they may already be
/// signed in, and the page hands a one-time code back through `d1vai://login`.
///
/// The code alone is worth nothing: it is exchanged together with `verifier`, which never leaves
/// this app (PKCE), and an answer to another request (`state`) is ignored.
public struct BrowserSignIn: Equatable, Sendable {
    public static let provider = "d1v"
    public static let page = URL(string: "https://www.d1v.ai/login")!

    public let state: String
    public let verifier: String

    public init(state: String = Self.random(), verifier: String = Self.random()) {
        self.state = state
        self.verifier = verifier
    }

    /// 32 random bytes, 43 characters.
    public static func random() -> String {
        var generator = SystemRandomNumberGenerator()
        return base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }))
    }

    var challenge: String { Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }

    public func url(device: String) -> URL {
        Self.page.appending(queryItems: [
            URLQueryItem(name: "app_login", value: "1"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "device", value: device),
        ])
    }

    /// Whether `url` is the browser's answer to any request of this kind.
    public static func isCallback(_ url: URL) -> Bool {
        OAuthCallback.isLoginCallback(url) && value("provider", in: url) == provider
    }

    /// Whether `url` answers this request.
    public func matches(_ url: URL) -> Bool {
        Self.isCallback(url) && Self.value("state", in: url) == state
    }

    private static func value(_ name: String, in url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
