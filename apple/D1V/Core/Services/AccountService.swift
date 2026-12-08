import Foundation

/// Profile, security, API keys, GitHub connection and invitations.
public struct AccountService: Sendable {
    private let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    // MARK: - Profile

    public func profile() async throws -> UserProfile {
        try await api.get("/api/user/info")
    }

    /// Sends only the changed fields; see `UserProfile.changes(from:)`.
    public func updateProfile(_ changes: [String: String]) async throws {
        guard !changes.isEmpty else { return }
        try await api.send(.put, "/api/user/info", body: changes)
    }

    /// Uploads an image and returns its public URL.
    public func uploadPicture(data: Data, filename: String, contentType: String) async throws -> String {
        let form = MultipartForm(files: [.init(filename: filename, contentType: contentType, data: data)])
        return try await api.upload("/api/upload/pic", form: form, timeout: 60)
    }

    // MARK: - Email and password

    /// Emails a code to the new address. `hasEmail` picks between changing and adding an address.
    public func sendEmailCode(to email: String, hasEmail: Bool) async throws {
        if hasEmail {
            try await api.send(.post, "/api/user/email/change/send", body: ["new_email": email, "locale": AppLocale.languageTag])
        } else {
            try await api.send(.post, "/api/user/bind-email/send", body: ["email": email, "locale": AppLocale.languageTag])
        }
    }

    public func confirmEmail(_ email: String, code: String, hasEmail: Bool) async throws {
        if hasEmail {
            try await api.send(.post, "/api/user/email/change/confirm", body: ["new_email": email, "code": code])
        } else {
            try await api.send(.post, "/api/user/bind-email/confirm", body: ["email": email, "code": code])
        }
    }

    public func setPassword(_ password: String) async throws {
        try await api.send(.post, "/api/user/password/set", body: ["password": password])
    }

    // MARK: - Account deletion

    /// Emails the confirmation code needed by `deleteAccount(code:)`.
    public func sendDeleteAccountCode() async throws {
        try await api.send(.post, "/api/user/account/delete/send", body: ["locale": AppLocale.languageTag])
    }

    /// Permanently deletes the account, its projects and its data.
    public func deleteAccount(code: String) async throws {
        try await api.send(.delete, "/api/user/account", body: ["code": code], timeout: 120)
    }

    // MARK: - API keys

    public func apiKeys() async throws -> [APIKey] {
        try await api.get("/api/user/api-keys")
    }

    public func createAPIKey(name: String) async throws -> CreatedAPIKey {
        try await api.post("/api/user/api-keys", body: ["name": name])
    }

    /// Revokes the key, then removes it from the list for good.
    public func deleteAPIKey(_ key: APIKey) async throws {
        if !key.isRevoked {
            try await api.send(.delete, "/api/user/api-keys/\(key.id)")
        }
        try await api.send(.delete, "/api/user/api-keys/\(key.id)/permanent")
    }

    // MARK: - GitHub

    private struct ConnectURL: Decodable {
        let url: String
    }

    public func gitHubConnection() async throws -> GitHubConnection {
        try await api.get("/api/github-app/status")
    }

    public func gitHubConnectURL() async throws -> URL {
        let result: ConnectURL = try await api.get("/api/github-app/connect-url")
        guard let url = URL(string: result.url), url.scheme?.hasPrefix("http") == true else { throw APIError.invalidURL }
        return url
    }

    public func disconnectGitHub() async throws {
        try await api.send(.delete, "/api/github-app/disconnect")
    }

    // MARK: - Invitations

    /// People who signed up with this account's invite code.
    public func invitees() async throws -> [User] {
        try await api.get("/api/user/invitations")
    }
}
