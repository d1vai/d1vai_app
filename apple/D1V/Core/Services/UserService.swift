import Foundation

public struct UserService: Sendable {
    private let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    public func info() async throws -> User {
        try await api.get("/api/user/info")
    }

    public func membership() async throws -> Membership {
        try await api.get("/api/user/membership")
    }

    public func acceptInvitation(code: String) async throws {
        try await api.send(.post, "/api/user/invitation/accept", body: ["invite_code": code])
    }
}
