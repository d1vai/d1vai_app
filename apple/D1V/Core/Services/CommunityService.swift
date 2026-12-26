import Foundation

/// Community showcase: posts, components, skills, likes and public profiles.
public struct CommunityService: Sendable {
    private let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    // MARK: - Posts

    public func posts(limit: Int = 30, offset: Int = 0, query: String? = nil) async throws -> [CommunityPost] {
        try await api.get("/api/community/posts", query: ["limit": String(limit), "offset": String(offset), "q": Self.clean(query)])
    }

    public func post(slug: String) async throws -> CommunityPost {
        try await api.get("/api/community/posts/\(Self.escape(slug))")
    }

    /// The community post of one of the user's projects; `nil` when it has never been shared.
    public func post(forProject projectId: String) async throws -> CommunityPost? {
        let value: JSONValue = try await api.get("/api/community/projects/\(Self.escape(projectId))/post")
        guard case .object = value, let data = try? JSONEncoder().encode(value) else { return nil }
        let post = try? Envelope.decoder.decode(CommunityPost.self, from: data)
        return (post?.id ?? 0) > 0 ? post : nil
    }

    private struct UpsertBody: Encodable {
        let project_id: String
        let title: String
        let summary: String
        let publish: Bool
    }

    /// Creates or updates the post for a project and makes it public or not. The server leaves an
    /// already public post public when `publish` is false, so its reply decides whether to take it down.
    public func upsertPost(projectId: String, title: String, summary: String, publish: Bool) async throws {
        let post: CommunityPost = try await api.post(
            "/api/community/posts", body: UpsertBody(project_id: projectId, title: title, summary: summary, publish: publish))
        if !publish, post.isPublished { try await unpublish(postId: post.id) }
    }

    public func publish(postId: Int) async throws {
        try await api.send(.post, "/api/community/posts/\(postId)/publish", body: [String: String]())
    }

    public func unpublish(postId: Int) async throws {
        try await api.send(.post, "/api/community/posts/\(postId)/unpublish", body: [String: String]())
    }

    // MARK: - Components and skills

    private struct ComponentPage: Decodable {
        let items: [CommunityComponent]

        init(from decoder: Decoder) throws {
            if let list = try? decoder.singleValueContainer().decode([CommunityComponent].self) {
                items = list
            } else {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                items = (try? c.decodeIfPresent([CommunityComponent].self, forKey: .items)) ?? []
            }
        }

        private enum CodingKeys: String, CodingKey { case items }
    }

    private struct LikeStat: Decodable {
        let contentId: String
        let likeCount: Int
        let isLiked: Bool

        private enum CodingKeys: String, CodingKey {
            case contentId = "content_id"
            case likeCount = "like_count"
            case isLiked = "is_liked"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            contentId = c.lenientString(.contentId) ?? ""
            likeCount = c.lenientInt(.likeCount) ?? 0
            isLiked = c.lenientBool(.isLiked) ?? false
        }
    }

    /// Components with their like counts merged in (the list endpoint does not carry them).
    public func components(limit: Int = 48, offset: Int = 0, query: String? = nil, category: String? = nil) async throws -> [CommunityComponent] {
        let page: ComponentPage = try await api.get("/api/community-components", query: [
            "limit": String(limit), "offset": String(offset), "q": Self.clean(query),
            "category": category == "all" ? nil : Self.clean(category),
        ])
        var items = page.items
        let ids = items.map(\.id).filter { !$0.isEmpty }
        guard !ids.isEmpty else { return items }
        let stats: [LikeStat] = (try? await api.get("/api/likes/stats", query: [
            "content_type": "community_component", "content_ids": ids.joined(separator: ","),
        ])) ?? []
        let byId = Dictionary(stats.map { ($0.contentId, $0) }, uniquingKeysWith: { first, _ in first })
        for index in items.indices {
            if let stat = byId[items[index].id] {
                items[index].likeCount = stat.likeCount
                items[index].isLiked = stat.isLiked
            }
        }
        return items
    }

    public func skills(limit: Int = 40, offset: Int = 0, query: String? = nil) async throws -> [CommunitySkill] {
        try await api.get("/api/community-skills", query: ["limit": String(limit), "offset": String(offset), "q": Self.clean(query)])
    }

    // MARK: - Likes

    private struct LikeBody: Encodable {
        let content_type: String
        let content_id: String
    }

    public func toggleLike(postId: Int) async throws -> LikeState {
        try await api.post("/api/likes/toggle", body: LikeBody(content_type: "community_post", content_id: String(postId)))
    }

    public func toggleLike(componentId: String) async throws -> LikeState {
        try await api.post("/api/likes/toggle", body: LikeBody(content_type: "community_component", content_id: componentId))
    }

    // MARK: - Public profiles

    public func publicUser(slug: String) async throws -> PublicUser {
        try await api.get("/api/user/public/slug/\(Self.escape(slug))")
    }

    public func promptActivity(slug: String, days: Int = 182) async throws -> PromptActivity {
        try await api.get("/api/user/activity/prompt-daily/slug/\(Self.escape(slug))", query: ["days": String(days)])
    }

    private static func clean(_ value: String?) -> String? {
        let trimmed = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func escape(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? value
    }
}
