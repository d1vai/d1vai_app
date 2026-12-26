#if DEBUG
import Foundation

/// Fixtures for the community screens.
public enum DemoCommunityFixtures {
    public static let posts: [CommunityPost] = {
        func ago(_ days: Double) -> String {
            ISO8601DateFormatter().string(from: Date().addingTimeInterval(-days * 86_400))
        }
        func author(_ slug: String) -> CommunityPost.Author { .init(slug: slug, email: "\(slug)@example.com") }
        return [
            CommunityPost(id: 108, slug: "bloom-florist", title: "Bloom Florist",
                          summary: "Online shop for a neighborhood florist with same-day delivery slots and a bouquet builder.",
                          content: "Built in a weekend for my sister's shop.\n\n**What's inside**\n\n- Bouquet builder with live pricing\n- Same-day delivery slots that close automatically\n- Stripe checkout and order emails\n\nFeel free to look around the live app. Feedback welcome!",
                          embedURL: "https://bloomflorist.example.com", author: author("avery"), likeCount: 42, isLiked: true,
                          createdAt: ago(2), publishedAt: ago(2), tags: ["shop", "stripe", "next.js"], projectId: "demo-1", userId: 1024),
            CommunityPost(id: 107, slug: "trailhead", title: "Trailhead",
                          summary: "Hiking route planner with offline maps, elevation profiles and shared trip plans.",
                          embedURL: "https://trailhead.example.com", author: author("mika"), likeCount: 87,
                          createdAt: ago(4), publishedAt: ago(4), tags: ["maps", "outdoors"], userId: 2001),
            CommunityPost(id: 106, slug: "ledgerly", title: "Ledgerly",
                          summary: "Invoicing dashboard for freelancers: recurring invoices, reminders and payouts.",
                          embedURL: "https://ledgerly.example.com", author: author("avery"), likeCount: 19,
                          createdAt: ago(9), publishedAt: ago(9), tags: ["saas", "finance"], projectId: "demo-3", userId: 1024),
            CommunityPost(id: 105, slug: "studio-notes", title: "Studio Notes",
                          summary: "A shared practice journal for a music school. Teachers leave audio feedback on each entry.",
                          author: author("noor"), likeCount: 31, createdAt: ago(12), publishedAt: ago(12), tags: ["education", "audio"], userId: 2002),
            CommunityPost(id: 104, slug: "pantry-pal", title: "Pantry Pal",
                          summary: "Scan receipts, track what's in the kitchen and get recipe ideas before food goes off.",
                          author: author("jonas"), likeCount: 64, createdAt: ago(15), publishedAt: ago(15), tags: ["ai", "food"], userId: 2003),
            CommunityPost(id: 103, slug: "court-time", title: "Court Time",
                          summary: "Booking for a community tennis club with member credits and waitlists.",
                          author: author("sofia"), likeCount: 12, createdAt: ago(21), publishedAt: ago(21), tags: ["booking"], userId: 2004),
            CommunityPost(id: 102, slug: "readwell", title: "Readwell",
                          summary: "Reading tracker for book clubs: schedules, spoiler-safe threads and a shared shelf.",
                          author: author("mika"), likeCount: 55, createdAt: ago(30), publishedAt: ago(30), tags: ["social", "books"], userId: 2001),
            CommunityPost(id: 101, slug: "tiny-crm", title: "Tiny CRM",
                          summary: "A CRM small enough to understand: contacts, deals and a weekly digest email.",
                          author: author("jonas"), likeCount: 23, createdAt: ago(44), publishedAt: ago(44), tags: ["saas", "crm"], userId: 2003),
        ]
    }()

    public static let components: [CommunityComponent] = [
        CommunityComponent(id: "c1", slug: "animated-hero", title: "Animated Hero", summary: "A centered marketing hero with animated headline words and two call-to-action buttons.", category: "hero", tags: ["hero", "animation"], dependencies: ["lucide-react"], likeCount: 18, isLiked: true),
        CommunityComponent(id: "c2", slug: "pricing-table", title: "Pricing Table", summary: "Three-tier pricing with a monthly and yearly switch and a highlighted plan.", category: "pricing", tags: ["pricing"], dependencies: [], likeCount: 27),
        CommunityComponent(id: "c3", slug: "dotted-globe", title: "Wireframe Dotted Globe", summary: "An interactive rotating canvas globe with dotted land masses and drag rotation.", category: "card", tags: ["globe", "canvas"], dependencies: ["d3"], likeCount: 41),
        CommunityComponent(id: "c4", slug: "command-palette", title: "Command Palette", summary: "Keyboard-first command menu with fuzzy search, groups and recent items.", category: "navigation", tags: ["search", "keyboard"], dependencies: ["cmdk"], likeCount: 33),
        CommunityComponent(id: "c5", slug: "testimonial-marquee", title: "Testimonial Marquee", summary: "Two rows of testimonial cards scrolling in opposite directions; pauses on hover.", category: "social-proof", tags: ["marquee"], dependencies: [], likeCount: 9),
        CommunityComponent(id: "c6", slug: "bento-grid", title: "Bento Grid", summary: "A responsive feature grid with mixed tile sizes and subtle hover lighting.", category: "feature", tags: ["grid", "layout"], dependencies: ["motion"], likeCount: 22),
    ]

    public static let skills: [CommunitySkill] = [
        CommunitySkill(id: 410, slug: "frontend-design", name: "Frontend Design", summary: "Guides AI agents to design and implement distinctive, production-ready pages, components and dashboards.", category: "design", sourceTags: ["frontend", "ui-design", "react", "css"], repoURL: "https://github.com/aiskillstore/marketplace", sourcePath: "skills/yyh211/frontend-design", version: "0715a6e09ea8", riskLevel: "content_only", publisher: .init(login: "yyh211", name: "YYH211", url: "https://github.com/yyh211")),
        CommunitySkill(id: 409, slug: "postgres-migrations", name: "Postgres Migrations", summary: "Plans and writes safe, reversible schema migrations and checks them against production data sizes.", category: "database", sourceTags: ["postgres", "sql", "migrations"], repoURL: "https://github.com/aiskillstore/marketplace", version: "9be1f0c3a2d4", riskLevel: "scripts", publisher: .init(login: "dbcraft", name: "DB Craft")),
        CommunitySkill(id: 408, slug: "stripe-checkout", name: "Stripe Checkout", summary: "Adds subscriptions and one-time payments with webhooks, customer portal and test-mode fixtures.", category: "payments", sourceTags: ["stripe", "billing"], repoURL: "https://github.com/aiskillstore/marketplace", version: "51c7de20bb10", riskLevel: "content_only", publisher: .init(login: "paykit", name: "Paykit")),
        CommunitySkill(id: 407, slug: "seo-audit", name: "SEO Audit", summary: "Reviews metadata, headings, sitemaps and structured data, then proposes prioritized fixes.", category: "marketing", sourceTags: ["seo", "content"], repoURL: "https://github.com/aiskillstore/marketplace", version: "aa02c4e87f31", riskLevel: "content_only", publisher: .init(login: "growthlab", name: "Growth Lab")),
        CommunitySkill(id: 406, slug: "playwright-e2e", name: "Playwright E2E", summary: "Writes and maintains end-to-end browser tests, including auth fixtures and visual checks.", category: "testing", sourceTags: ["testing", "playwright"], repoURL: "https://github.com/aiskillstore/marketplace", version: "c03b11d0e9af", riskLevel: "executes_code", publisher: .init(login: "qa-tools", name: "QA Tools")),
    ]

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var posts = DemoCommunityFixtures.posts
        var components = DemoCommunityFixtures.components
    }

    private static func json<T: Encodable>(_ value: T) -> JSONValue {
        guard let data = try? JSONEncoder().encode(value),
              let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { return .null }
        return json
    }

    public static func install(on server: DemoServer = .shared) {
        let state = State()

        server.register(.get, "/api/community/posts") { request in
            state.lock.lock(); defer { state.lock.unlock() }
            let needle = (request.query["q"] ?? "").lowercased()
            let visible = state.posts.filter { $0.isPublished || $0.userId == DemoData.user.id }
            return json(needle.isEmpty ? visible : visible.filter { ($0.title + " " + $0.summary).lowercased().contains(needle) })
        }
        server.register(.get, "/api/community/posts/{slug}") { request in
            state.lock.lock(); defer { state.lock.unlock() }
            guard let post = state.posts.first(where: { $0.slug == request.params["slug"] }) else {
                throw APIError.business(code: 40400, message: "Post not found")
            }
            return json(post)
        }
        server.register(.get, "/api/community/projects/{id}/post") { request in
            state.lock.lock(); defer { state.lock.unlock() }
            return state.posts.first { $0.projectId == request.params["id"] }.map(json) ?? .null
        }
        server.register(.post, "/api/community/posts") { request in
            state.lock.lock(); defer { state.lock.unlock() }
            let projectId = request.body?["project_id"]?.stringValue ?? ""
            let title = request.body?["title"]?.stringValue ?? ""
            let summary = request.body?["summary"]?.stringValue ?? ""
            let publish = request.body?["publish"]?.boolValue ?? false
            if let index = state.posts.firstIndex(where: { $0.projectId == projectId }) {
                state.posts[index].title = title
                state.posts[index].summary = summary
                // Like the server: saving never takes a public post down.
                if publish { state.posts[index].status = "published" }
                return json(state.posts[index])
            }
            let now = ISO8601DateFormatter().string(from: Date())
            let post = CommunityPost(id: (state.posts.map(\.id).max() ?? 100) + 1, slug: projectId, title: title, summary: summary,
                                     author: .init(slug: DemoData.user.slug, email: DemoData.user.email), createdAt: now, publishedAt: now,
                                     projectId: projectId, status: publish ? "published" : "draft", userId: DemoData.user.id)
            state.posts.insert(post, at: 0)
            return json(post)
        }
        for (action, status) in [("publish", "published"), ("unpublish", "draft")] {
            server.register(.post, "/api/community/posts/{id}/\(action)") { request in
                state.lock.lock(); defer { state.lock.unlock() }
                if let index = state.posts.firstIndex(where: { String($0.id) == request.params["id"] }) {
                    state.posts[index].status = status
                }
                return nil
            }
        }
        server.register(.post, "/api/likes/toggle") { request in
            state.lock.lock(); defer { state.lock.unlock() }
            let id = request.body?["content_id"]?.stringValue ?? ""
            if request.body?["content_type"]?.stringValue == "community_post",
               let index = state.posts.firstIndex(where: { String($0.id) == id }) {
                state.posts[index].isLiked.toggle()
                state.posts[index].likeCount += state.posts[index].isLiked ? 1 : -1
                return ["liked": .bool(state.posts[index].isLiked), "like_count": .number(Double(state.posts[index].likeCount))]
            }
            if let index = state.components.firstIndex(where: { $0.id == id }) {
                state.components[index].isLiked.toggle()
                state.components[index].likeCount += state.components[index].isLiked ? 1 : -1
                return ["liked": .bool(state.components[index].isLiked), "like_count": .number(Double(state.components[index].likeCount))]
            }
            throw APIError.business(code: 40400, message: "Content not found")
        }
        server.register(.get, "/api/community-components") { request in
            state.lock.lock(); defer { state.lock.unlock() }
            let needle = (request.query["q"] ?? "").lowercased()
            let category = request.query["category"] ?? ""
            let items = state.components.filter {
                (needle.isEmpty || ($0.title + " " + $0.summary).lowercased().contains(needle)) && (category.isEmpty || $0.category == category)
            }
            return ["items": json(items), "total": .number(Double(items.count))]
        }
        server.register(.get, "/api/likes/stats") { _ in
            state.lock.lock(); defer { state.lock.unlock() }
            return .array(state.components.map {
                ["content_id": .string($0.id), "like_count": .number(Double($0.likeCount)), "is_liked": .bool($0.isLiked)]
            })
        }
        server.register(.get, "/api/community-skills") { request in
            let needle = (request.query["q"] ?? "").lowercased()
            return json(needle.isEmpty ? skills : skills.filter { ($0.name + " " + $0.summary).lowercased().contains(needle) })
        }
        server.register(.get, "/api/user/public/slug/{slug}") { request in
            let slug = request.params["slug"] ?? ""
            return ["id": .number(Double(abs(slug.hashValue % 9000) + 1000)), "slug": .string(slug), "picture": "",
                    "is_company": .bool(slug == "mika"), "company_name": slug == "mika" ? "Northwind Studio" : "",
                    "company_website": slug == "mika" ? "https://northwind.example.com" : "", "industry": ""]
        }
        server.register(.get, "/api/user/activity/prompt-daily/slug/{slug}") { request in
            let days = Int(request.query["days"] ?? "") ?? 182
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateFormat = "yyyy-MM-dd"
            let seed = (request.params["slug"] ?? "").unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) % 9973 }
            var counts: [JSONValue] = []
            for offset in stride(from: days - 1, through: 0, by: -1) {
                let date = Date().addingTimeInterval(-Double(offset) * 86_400)
                let noise = (seed &+ offset &* 37 &+ (offset * offset) % 11) % 13
                let weekday = Calendar(identifier: .gregorian).component(.weekday, from: date)
                let count = (weekday == 1 || weekday == 7) ? (noise > 10 ? noise - 8 : 0) : (noise < 4 ? 0 : noise * 2 - 5)
                counts.append(["date": .string(formatter.string(from: date)), "count": .number(Double(count))])
            }
            return ["start_date": counts.first?["date"] ?? "", "end_date": counts.last?["date"] ?? "", "days": .number(Double(days)), "counts": .array(counts)]
        }
    }
}
#endif
