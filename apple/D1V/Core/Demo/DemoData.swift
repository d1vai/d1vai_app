#if DEBUG
import Foundation

/// Built-in fixtures for the screens owned by the foundation: account, membership, projects, wallet balances.
public enum DemoData {
    public static let token = "demo-token"

    public static let user = User(
        id: 1024, slug: "avery", email: "avery@example.com", isOnboarded: true,
        inviteCode: "AVERY24", referralCode: "D1VLAB", lastLoginType: "apple"
    )

    public static func membership(plan: Plan = DemoMode.plan, projects: Int) -> Membership {
        let period = (start: "2026-12-01T00:00:00Z", end: "2027-01-01T00:00:00Z")
        switch plan {
        case .free:
            return Membership(
                isMember: false, plan: .free, source: "free",
                limits: .init(maxProjects: 10, workspaceSecondsPerMonth: 3 * 3600, workspaceProfile: "basic", workspaceStorageGib: 5, maxCloudComputers: 1),
                usage: .init(projects: projects, workspaceSeconds: 9_400, periodStart: period.start, periodEnd: period.end),
                canCreateProject: projects < 10
            )
        case .build:
            return Membership(
                isMember: true, plan: .build, source: "subscription", expiresAt: period.end,
                limits: .init(maxProjects: 200, workspaceSecondsPerMonth: 50 * 3600, workspaceProfile: "standard", workspaceStorageGib: 15, maxCloudComputers: 3),
                usage: .init(projects: projects, workspaceSeconds: 64_800, periodStart: period.start, periodEnd: period.end)
            )
        case .launch:
            return Membership(
                isMember: true, plan: .launch, source: "subscription", expiresAt: period.end,
                limits: .init(maxProjects: 2000, workspaceSecondsPerMonth: nil, workspaceProfile: "performance", workspaceStorageGib: 50, maxCloudComputers: 10),
                usage: .init(projects: projects, workspaceSeconds: 412_000, periodStart: period.start, periodEnd: period.end)
            )
        }
    }

    public static let projects: [Project] = {
        func ago(_ hours: Double) -> String {
            ISO8601DateFormatter().string(from: Date().addingTimeInterval(-hours * 3600))
        }
        return [
            Project(id: "demo-1", name: "Bloom Florist", summary: "Online shop for a neighborhood florist with same-day delivery slots.",
                    createdAt: ago(900), updatedAt: ago(0.4), emoji: "💐", tags: ["shop"],
                    latestPreviewUrl: "https://bloom-preview.d1v.app", latestProdDeploymentUrl: "https://bloomflorist.example.com",
                    vercelProdDomain: "bloomflorist.example.com", databaseId: "41", payId: "pay_demo"),
            Project(id: "demo-2", name: "Trailhead", summary: "Hiking route planner with offline maps and elevation profiles.",
                    createdAt: ago(600), updatedAt: ago(5), emoji: "🥾", tags: ["maps"],
                    latestPreviewUrl: "https://trailhead-preview.d1v.app", databaseId: "42"),
            Project(id: "demo-3", name: "Ledgerly", summary: "Invoicing dashboard for freelancers, with Stripe payouts.",
                    createdAt: ago(480), updatedAt: ago(26), emoji: "📒", tags: ["saas"],
                    latestProdDeploymentUrl: "https://ledgerly.example.com", vercelProdDomain: "ledgerly.example.com", databaseId: "43"),
            Project(id: "demo-4", name: "Studio Notes", summary: "Shared practice journal for a music school.",
                    createdAt: ago(300), updatedAt: ago(52), emoji: "🎹"),
            Project(id: "demo-5", name: "Pantry Pal", summary: "Scan receipts, track what's in the kitchen, get recipe ideas.",
                    createdAt: ago(200), updatedAt: ago(120), emoji: "🥫", status: "creating"),
            Project(id: "demo-6", name: "Launch Countdown", summary: "Landing page with a waitlist for a product launch.",
                    createdAt: ago(1500), updatedAt: ago(700), emoji: "🚀", status: "archived"),
        ]
    }()

    public static let templates: [ProjectTemplate] = [
        ProjectTemplate(templateRepo: "d1v-community/next-saas-template", name: "SaaS Starter", summary: "Auth, database and billing wired up.", category: "saas", featured: true, rank: 1),
        ProjectTemplate(templateRepo: "d1v-community/storefront-template", name: "Storefront", summary: "Product catalog, cart and checkout.", category: "commerce", featured: true, rank: 2),
        ProjectTemplate(templateRepo: "d1v-community/landing-template", name: "Landing Page", summary: "A fast marketing page with a waitlist form.", category: "marketing", rank: 3),
    ]

    /// Mutable state behind the fixtures, so create and delete behave realistically.
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var projects = DemoData.projects
        var counter = 0
    }

    private static func json<T: Encodable>(_ value: T) -> JSONValue {
        guard let data = try? JSONEncoder().encode(value),
              let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { return .null }
        return json
    }

    /// Registers the foundation's fixtures.
    public static func install(on server: DemoServer = .shared) {
        let state = State()

        server.register(.get, "/api/user/info") { _ in json(user) }
        server.register(.get, "/api/user/membership") { _ in
            state.lock.lock(); defer { state.lock.unlock() }
            return json(membership(projects: state.projects.count))
        }
        server.register(.get, "/api/projects") { _ in
            state.lock.lock(); defer { state.lock.unlock() }
            return json(state.projects)
        }
        server.register(.get, "/api/projects/templates") { _ in json(templates) }
        server.register(.get, "/api/projects/{id}") { request in
            state.lock.lock(); defer { state.lock.unlock() }
            guard let project = state.projects.first(where: { $0.id == request.params["id"] }) else {
                throw APIError.business(code: 40400, message: "Project not found")
            }
            return json(project)
        }
        server.register(.post, "/api/projects/create-with-integrations") { request in
            state.lock.lock(); defer { state.lock.unlock() }
            let current = membership(projects: state.projects.count)
            if state.projects.count >= current.limits.maxProjects {
                throw APIError.projectLimitReached(
                    message: "Your \(current.plan.rawValue) plan allows up to \(current.limits.maxProjects) projects. Upgrade your plan to create more."
                )
            }
            state.counter += 1
            let prompt = request.body?["prompt"]?.stringValue ?? ""
            let now = ISO8601DateFormatter().string(from: Date())
            let name = request.body?["project_name"]?.stringValue
            let project = Project(
                id: "demo-new-\(state.counter)",
                name: name ?? prompt.split(separator: " ").prefix(3).joined(separator: " ").capitalized,
                summary: prompt, createdAt: now, updatedAt: now, emoji: "✨", status: name == nil ? "creating" : "active",
                kind: request.body?["project_kind"]?.stringValue ?? "app"
            )
            state.projects.insert(project, at: 0)
            guard request.body?["project_kind"]?.stringValue == "dev_environment" else { return ["project": json(project), "session": nil] }
            // A project environment comes back with its provisioned variables (demo values).
            var variables: [JSONValue] = [["key": "D1V_PROJECT_ID", "value": .string(project.id), "integration": "other"]]
            if request.body?["enable_newapi"]?.boolValue != false {
                variables += [["key": "D1V_PAI_API_KEY", "value": "sk-demo-pai", "integration": "newapi"],
                              ["key": "D1V_PAI_BASE_URL", "value": "https://pai.d1v.ai/v1", "integration": "newapi"]]
            }
            if request.body?["enable_database"]?.boolValue != false {
                variables.append(["key": "DATABASE_URL", "value": "postgres://demo", "integration": "database"])
            }
            return ["project": json(project), "session": nil, "environment_variables": .array(variables)]
        }
        server.register(.delete, "/api/projects/{id}") { request in
            state.lock.lock(); defer { state.lock.unlock() }
            state.projects.removeAll { $0.id == request.params["id"] }
            return nil
        }
        server.register(.get, "/api/wallet/balances") { _ in
            json(WalletBalances(expiringUSD: 4.2, expiringExpiresAt: "2027-01-01T00:00:00Z", nonExpiringUSD: 12.5, reportedTotalUSD: 16.7))
        }
    }
}
#endif
