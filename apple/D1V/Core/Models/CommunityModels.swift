import Foundation

/// A project showcased in the community, from `GET /api/community/posts`.
public struct CommunityPost: Codable, Hashable, Identifiable, Sendable {
    public struct Author: Codable, Hashable, Sendable {
        public var slug: String?
        public var email: String?
        public var picture: String?

        public init(slug: String? = nil, email: String? = nil, picture: String? = nil) {
            self.slug = slug
            self.email = email
            self.picture = picture
        }

        /// The public handle, falling back to the part of the email before the `@`.
        public var displayName: String {
            if let slug, !slug.isEmpty { return slug }
            if let email, let name = email.split(separator: "@").first { return String(name) }
            return ""
        }
    }

    public var id: Int
    public var slug: String
    public var title: String
    public var summary: String
    public var content: String
    public var coverURL: String?
    public var embedURL: String?
    public var author: Author?
    public var likeCount: Int
    public var commentCount: Int
    public var isLiked: Bool
    public var createdAt: String
    public var updatedAt: String
    public var publishedAt: String?
    public var tags: [String]
    public var projectId: String?
    public var status: String
    public var userId: Int?

    private enum CodingKeys: String, CodingKey {
        case id, slug, title, summary, content, author, tags, status
        case coverURL = "cover_url"
        case imageURL = "image_url"
        case embedURL = "embed_url"
        case likeCount = "like_count"
        case commentCount = "comment_count"
        case isLiked = "is_liked"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case publishedAt = "published_at"
        case projectId = "project_id"
        case userId = "user_id"
    }

    public init(id: Int, slug: String, title: String, summary: String = "", content: String = "", coverURL: String? = nil,
                embedURL: String? = nil, author: Author? = nil, likeCount: Int = 0, commentCount: Int = 0, isLiked: Bool = false,
                createdAt: String = "", updatedAt: String = "", publishedAt: String? = nil, tags: [String] = [],
                projectId: String? = nil, status: String = "published", userId: Int? = nil) {
        self.id = id
        self.slug = slug
        self.title = title
        self.summary = summary
        self.content = content
        self.coverURL = coverURL
        self.embedURL = embedURL
        self.author = author
        self.likeCount = likeCount
        self.commentCount = commentCount
        self.isLiked = isLiked
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.publishedAt = publishedAt
        self.tags = tags
        self.projectId = projectId
        self.status = status
        self.userId = userId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientInt(.id) ?? 0
        slug = c.lenientString(.slug) ?? String(id)
        title = c.lenientString(.title) ?? ""
        summary = c.lenientString(.summary) ?? ""
        content = c.lenientString(.content) ?? ""
        coverURL = c.lenientString(.coverURL) ?? c.lenientString(.imageURL)
        embedURL = c.lenientString(.embedURL)
        author = try? c.decodeIfPresent(Author.self, forKey: .author)
        likeCount = c.lenientInt(.likeCount) ?? 0
        commentCount = c.lenientInt(.commentCount) ?? 0
        isLiked = c.lenientBool(.isLiked) ?? false
        createdAt = c.lenientString(.createdAt) ?? ""
        updatedAt = c.lenientString(.updatedAt) ?? ""
        publishedAt = c.lenientString(.publishedAt)
        tags = (try? c.decodeIfPresent([String].self, forKey: .tags)) ?? []
        projectId = c.lenientString(.projectId)
        status = c.lenientString(.status) ?? ""
        userId = c.lenientInt(.userId)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(slug, forKey: .slug)
        try c.encode(title, forKey: .title)
        try c.encode(summary, forKey: .summary)
        try c.encode(content, forKey: .content)
        try c.encodeIfPresent(coverURL, forKey: .coverURL)
        try c.encodeIfPresent(embedURL, forKey: .embedURL)
        try c.encodeIfPresent(author, forKey: .author)
        try c.encode(likeCount, forKey: .likeCount)
        try c.encode(commentCount, forKey: .commentCount)
        try c.encode(isLiked, forKey: .isLiked)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encodeIfPresent(publishedAt, forKey: .publishedAt)
        try c.encode(tags, forKey: .tags)
        try c.encodeIfPresent(projectId, forKey: .projectId)
        try c.encode(status, forKey: .status)
        try c.encodeIfPresent(userId, forKey: .userId)
    }

    public var isPublished: Bool { status.lowercased() == "published" }
    public var publishedDate: Date? { DateParsing.parse(publishedAt) ?? DateParsing.parse(createdAt) }
    public var cover: URL? { CommunityLinks.url(coverURL) }
    public var liveURL: URL? { CommunityLinks.url(embedURL) }
    /// The page to share.
    public var shareURL: URL { CommunityLinks.post(slug: slug) }
}

/// A reusable UI component, from `GET /api/community-components`.
public struct CommunityComponent: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var slug: String
    public var title: String
    public var summary: String
    public var category: String
    public var previewImageURL: String?
    public var tags: [String]
    public var dependencies: [String]
    public var likeCount: Int
    public var isLiked: Bool

    private enum CodingKeys: String, CodingKey {
        case id, slug, title, category, tags, dependencies
        case summary = "description"
        case previewImageURL = "preview_image_url"
        case previewImageURLCamel = "previewImageUrl"
        case likeCount = "like_count"
        case isLiked = "is_liked"
    }

    public init(id: String, slug: String, title: String, summary: String = "", category: String = "", previewImageURL: String? = nil,
                tags: [String] = [], dependencies: [String] = [], likeCount: Int = 0, isLiked: Bool = false) {
        self.id = id
        self.slug = slug
        self.title = title
        self.summary = summary
        self.category = category
        self.previewImageURL = previewImageURL
        self.tags = tags
        self.dependencies = dependencies
        self.likeCount = likeCount
        self.isLiked = isLiked
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientString(.id) ?? ""
        slug = c.lenientString(.slug) ?? ""
        title = c.lenientString(.title) ?? ""
        summary = c.lenientString(.summary) ?? ""
        category = c.lenientString(.category) ?? ""
        previewImageURL = c.lenientString(.previewImageURL) ?? c.lenientString(.previewImageURLCamel)
        tags = (try? c.decodeIfPresent([String].self, forKey: .tags)) ?? []
        dependencies = (try? c.decodeIfPresent([String].self, forKey: .dependencies)) ?? []
        likeCount = c.lenientInt(.likeCount) ?? 0
        isLiked = c.lenientBool(.isLiked) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(slug, forKey: .slug)
        try c.encode(title, forKey: .title)
        try c.encode(summary, forKey: .summary)
        try c.encode(category, forKey: .category)
        try c.encodeIfPresent(previewImageURL, forKey: .previewImageURL)
        try c.encode(tags, forKey: .tags)
        try c.encode(dependencies, forKey: .dependencies)
        try c.encode(likeCount, forKey: .likeCount)
        try c.encode(isLiked, forKey: .isLiked)
    }

    public var previewImage: URL? { CommunityLinks.url(previewImageURL) }
    /// The interactive preview page.
    public var previewURL: URL { CommunityLinks.componentPreview(slug: slug) }
}

/// An agent skill published to the community, from `GET /api/community-skills`.
public struct CommunitySkill: Codable, Hashable, Identifiable, Sendable {
    public struct Publisher: Codable, Hashable, Sendable {
        public var login: String?
        public var name: String?
        public var url: String?
        public var avatarURL: String?

        private enum CodingKeys: String, CodingKey {
            case login, name, url
            case avatarURL = "avatar_url"
        }

        public init(login: String? = nil, name: String? = nil, url: String? = nil, avatarURL: String? = nil) {
            self.login = login
            self.name = name
            self.url = url
            self.avatarURL = avatarURL
        }

        public var displayName: String { [name, login].compactMap { $0 }.first { !$0.isEmpty } ?? "" }
    }

    public var id: Int
    public var slug: String
    public var name: String
    public var summary: String
    public var category: String
    public var sourceTags: [String]
    public var repoURL: String
    public var sourcePath: String?
    public var version: String?
    public var riskLevel: String?
    public var publisher: Publisher?

    private enum CodingKeys: String, CodingKey {
        case id, slug, name, category, version, publisher
        case summary = "description"
        case sourceTags = "source_tags"
        case repoURL = "repo_url"
        case sourcePath = "source_path"
        case riskLevel = "risk_level"
    }

    public init(id: Int, slug: String, name: String, summary: String = "", category: String = "", sourceTags: [String] = [],
                repoURL: String = "", sourcePath: String? = nil, version: String? = nil, riskLevel: String? = nil, publisher: Publisher? = nil) {
        self.id = id
        self.slug = slug
        self.name = name
        self.summary = summary
        self.category = category
        self.sourceTags = sourceTags
        self.repoURL = repoURL
        self.sourcePath = sourcePath
        self.version = version
        self.riskLevel = riskLevel
        self.publisher = publisher
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientInt(.id) ?? 0
        slug = c.lenientString(.slug) ?? ""
        name = c.lenientString(.name) ?? ""
        summary = c.lenientString(.summary) ?? ""
        category = c.lenientString(.category) ?? ""
        sourceTags = (try? c.decodeIfPresent([String].self, forKey: .sourceTags)) ?? []
        repoURL = c.lenientString(.repoURL) ?? ""
        sourcePath = c.lenientString(.sourcePath)
        version = c.lenientString(.version)
        riskLevel = c.lenientString(.riskLevel)
        publisher = try? c.decodeIfPresent(Publisher.self, forKey: .publisher)
    }

    /// The skill's folder on GitHub when the path is known, otherwise the repository.
    public var sourceURL: URL? {
        guard let repo = CommunityLinks.url(repoURL) else { return nil }
        guard let sourcePath, !sourcePath.isEmpty, repo.host?.contains("github.com") == true else { return repo }
        return repo.appendingPathComponent("tree/HEAD").appendingPathComponent(sourcePath)
    }
}

/// A user's public profile, from `GET /api/user/public/slug/{slug}`.
public struct PublicUser: Decodable, Hashable, Sendable {
    public var id: Int
    public var slug: String
    public var picture: String
    public var isCompany: Bool
    public var companyName: String
    public var companyWebsite: String
    public var industry: String

    private enum CodingKeys: String, CodingKey {
        case id, slug, picture, industry
        case isCompany = "is_company"
        case companyName = "company_name"
        case companyWebsite = "company_website"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientInt(.id) ?? 0
        slug = c.lenientString(.slug) ?? ""
        picture = c.lenientString(.picture) ?? ""
        isCompany = c.lenientBool(.isCompany) ?? false
        companyName = c.lenientString(.companyName) ?? ""
        companyWebsite = c.lenientString(.companyWebsite) ?? ""
        industry = c.lenientString(.industry) ?? ""
    }
}

/// Prompts sent per day, for the activity heatmap.
public struct PromptActivity: Decodable, Equatable, Sendable {
    public struct Day: Decodable, Equatable, Sendable {
        /// `YYYY-MM-DD` in UTC.
        public var date: String
        public var count: Int

        public init(date: String, count: Int) {
            self.date = date
            self.count = count
        }

        private enum CodingKeys: String, CodingKey { case date, count }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            date = c.lenientString(.date) ?? ""
            count = c.lenientInt(.count) ?? 0
        }
    }

    public var startDate: String
    public var endDate: String
    public var counts: [Day]

    private enum CodingKeys: String, CodingKey {
        case startDate = "start_date"
        case endDate = "end_date"
        case counts
    }

    public init(startDate: String, endDate: String, counts: [Day]) {
        self.startDate = startDate
        self.endDate = endDate
        self.counts = counts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        startDate = c.lenientString(.startDate) ?? ""
        endDate = c.lenientString(.endDate) ?? ""
        counts = (try? c.decodeIfPresent([Day].self, forKey: .counts)) ?? []
    }

    public var total: Int { counts.reduce(0) { $0 + $1.count } }
    public var activeDays: Int { counts.filter { $0.count > 0 }.count }
}

/// Result of `POST /api/likes/toggle`.
public struct LikeState: Decodable, Equatable, Sendable {
    public var isLiked: Bool
    public var likeCount: Int?

    private enum CodingKeys: String, CodingKey {
        case isLiked = "is_liked"
        case liked
        case likeCount = "like_count"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isLiked = c.lenientBool(.isLiked) ?? c.lenientBool(.liked) ?? false
        likeCount = c.lenientInt(.likeCount)
    }
}

/// Web pages for community content.
public enum CommunityLinks {
    public static let site = URL(string: "https://www.d1v.ai")!

    public static func post(slug: String) -> URL {
        site.appendingPathComponent("c").appendingPathComponent(slug)
    }

    public static func componentPreview(slug: String) -> URL {
        site.appendingPathComponent("compreview").appendingPathComponent(slug)
    }

    public static func user(slug: String) -> URL {
        site.appendingPathComponent("u").appendingPathComponent(slug)
    }

    /// An http(s) URL, or nil for empty and unsupported strings.
    public static func url(_ raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }
}
