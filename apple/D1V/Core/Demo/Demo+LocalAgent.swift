#if DEBUG
import Foundation

/// A scripted stand-in for the local daemon `d1vd`, for demo mode and tests.
///
/// Speaks the real wire protocol over `ScriptedLocalTransport`: answers every client → daemon
/// method, replays events on `events.subscribe`, and pushes notifications. The scenario has five
/// sessions in three project folders (one with an `explore#2` subagent, a pending approval and a
/// nested child session; one finished with a recap; one interrupted), six tasks of mixed kinds and
/// states whose CPU, memory and output tick every two seconds, and a scripted agent that answers
/// messages and approvals with streamed text. New sessions start with a placeholder title that is
/// replaced by a quick heuristic one, then by a generated one with an emoji, `titleDelay` later.
public final class DemoLocalDaemon: @unchecked Sendable {
    public static let shared = DemoLocalDaemon()

    let queue = DispatchQueue(label: "ai.d1v.demo.local-daemon")
    private var sessions: [LocalSessionInfo] = []
    private var events: [LocalSessionID: [LocalEvent]] = [:]
    private var tasks: [LocalTaskInfo] = []
    private var outputs: [LocalTaskID: String] = [:]
    private var connections: [ScriptedLocalTransport] = []
    private var opened = 0
    /// How many connections clients have opened so far (a reconnect adds one).
    public var openedConnectionCount: Int { queue.sync { opened } }
    private var timer: DispatchSourceTimer?
    private var tick = 0
    private var counter = 100
    /// Bumped whenever a session's titles are scheduled, so an older schedule gives way to a newer one.
    private var titleGenerations: [LocalSessionID: Int] = [:]
    /// The `.env` of each folder: bloom-shop is bound to the Bloom Florist environment, bloom-docs
    /// has a `.env` without one, other folders have none.
    private var envFiles: [String: [String: String]] = [:]
    /// The account's default environment (`account.*`); only whether a key was given is kept.
    private var defaultEnv: LocalDefaultEnv?
    /// Cloud Computer (`remote.*`, see `Demo+LocalRemote.swift`).
    var remoteStatus: LocalRemoteStatus
    /// While set, every `remote.*` change is refused with this message (tests).
    var remoteRefusal: String?
    /// While set, `sessions.update` is refused with this message (tests).
    private var updateRefusal: String?
    /// False plays a daemon without `remote.*`.
    private let supportsRemote: Bool
    /// Every request received, in order (method and the whole frame), for tests.
    private var received: [(method: String, frame: Data)] = []
    let stepDelay: TimeInterval
    private let tickInterval: TimeInterval?
    private let titleDelay: TimeInterval
    /// Messages sent with `queue` while a session's turn runs, waiting for it to end (`inbox.*`).
    private var inbox: [LocalSessionID: [LocalInboxEntry]] = [:]
    /// False plays a daemon that predates the inbox methods: they answer `method_not_found` and
    /// every message is answered at once, as before.
    private let supportsInbox: Bool
    /// False plays a daemon without `chrome.*`.
    private let supportsBrowser: Bool
    private var connectingBrowser: String?
    private var connectedBrowsers: [String] = []
    /// False plays a daemon that can only rewind the conversation: no `sessions.rewind_preview`,
    /// and `restore` is ignored.
    private let supportsFileRewind: Bool
    /// What a preview answers, and a rewind with files then reports.
    private var fileRewind: LocalFileRestoreReport

    /// `stepDelay` paces the scripted agent; `tickInterval` nil turns resource ticks off (tests);
    /// `titleDelay` is how long a generated title takes.
    public init(stepDelay: TimeInterval = 0.35, tickInterval: TimeInterval? = 2, titleDelay: TimeInterval = 1.5,
                supportsInbox: Bool = true, supportsBrowser: Bool = true, supportsFileRewind: Bool = true, fileRewind: LocalFileRestoreReport = LocalFileRestoreReport(),
                remote: DemoRemoteScenario = .launch, supportsRemote: Bool = true) {
        self.remoteStatus = remote.status(now: Self.now())
        self.supportsRemote = supportsRemote
        self.stepDelay = stepDelay
        self.tickInterval = tickInterval
        self.titleDelay = titleDelay
        self.supportsInbox = supportsInbox
        self.supportsBrowser = supportsBrowser
        self.supportsFileRewind = supportsFileRewind
        self.fileRewind = fileRewind
        seed(now: Self.now())
    }

    /// A new connection, as if the app had connected to the socket.
    public func connect() -> ScriptedLocalTransport {
        let transport = ScriptedLocalTransport { [weak self] line, transport in
            guard let self else { return [] }
            return self.queue.sync { self.handle(line, from: transport) }
        }
        transport.onClose = { [weak self, weak transport] in
            self?.queue.async { self?.connections.removeAll { $0 === transport } }
        }
        queue.sync {
            connections.append(transport)
            opened += 1
            startTicking()
        }
        return transport
    }

    /// Refuses `sessions.update` from now on (tests).
    func refuseUpdates(_ message: String?) { queue.sync { updateRefusal = message } }

    /// Changes what a rewind reports about files (tests).
    func setFileRewind(_ report: LocalFileRestoreReport) { queue.sync { fileRewind = report } }

    /// Drops every connection, like a daemon restart; clients reconnect.
    public func dropConnections() {
        let dropped = queue.sync { () -> [ScriptedLocalTransport] in
            defer { connections.removeAll() }
            return connections
        }
        dropped.forEach { $0.disconnect() }
    }

    /// The params of every `method` request received so far, oldest first.
    public func receivedParams<P: Decodable>(_ method: String, as type: P.Type) -> [P] {
        queue.sync { received.filter { $0.method == method }.compactMap { try? LocalParams<P>.decode($0.frame) } }
    }

    static func now() -> LocalMillis { LocalMillis(Date().timeIntervalSince1970 * 1000) }

    // MARK: - Scenario

    static let checkoutSession = "ses_checkout"
    static let docsSession = "ses_docs"
    /// Started by the checkout session to map payment code; nested under it in the sidebar.
    static let exploreSession = "ses_explore"
    static let releaseSession = "ses_release"
    static let emailsSession = "ses_emails"
    /// Title of a session nobody has named yet.
    static let placeholderTitle = "New session"

    private func seed(now: LocalMillis) {
        let minute: LocalMillis = 60_000
        let shop = "/Users/avery/code/bloom-shop"
        let docsRoot = "/Users/avery/code/bloom-docs"
        let cli = "/Users/avery/code/bloom-cli"
        sessions = [
            LocalSessionInfo(id: Self.checkoutSession, title: "Apple Pay in checkout", cwd: shop, state: .waiting,
                             preset: .ask, model: "d1v-coder", color: 6, lastSeq: 0, createdAt: now - 42 * minute, updatedAt: now - 1 * minute,
                             emoji: "🛒", titleSource: .auto, projectRoot: shop, branch: "feature/apple-pay"),
            LocalSessionInfo(id: Self.docsSession, title: "Fix docs links", cwd: docsRoot, state: .idle,
                             preset: .acceptEdits, model: "d1v-coder", color: 1, lastSeq: 0, createdAt: now - 180 * minute, updatedAt: now - 25 * minute,
                             emoji: "📝", titleSource: .user, projectRoot: docsRoot, branch: "main"),
            LocalSessionInfo(id: Self.exploreSession, title: "Map payment intents", cwd: shop + "/.d1v/worktrees/explore-2",
                             parentId: Self.checkoutSession, state: .idle, preset: .readOnly, model: "d1v-coder", color: 6, lastSeq: 0,
                             createdAt: now - 37 * minute, updatedAt: now - 30 * minute,
                             emoji: "🔍", titleSource: .auto, projectRoot: shop, branch: "explore-2", worktree: true),
            LocalSessionInfo(id: Self.releaseSession, title: "Speed up the release build", cwd: cli, state: .running,
                             preset: .acceptEdits, model: "d1v-coder", color: 3, lastSeq: 0, createdAt: now - 300 * minute, updatedAt: now - 190 * minute,
                             emoji: "⚡️", titleSource: .auto, projectRoot: cli, branch: "perf/release-build"),
            LocalSessionInfo(id: Self.emailsSession, title: "Order emails in Spanish", cwd: shop, state: .idle,
                             preset: .ask, model: "d1v-coder", color: 9, lastSeq: 0, createdAt: now - 3_000 * minute, updatedAt: now - 2_880 * minute,
                             emoji: "🌐", titleSource: .auto, projectRoot: shop, branch: "main"),
        ]

        envFiles = [
            shop: ["D1V_PROJECT_ID": "demo-1", "D1V_PAI_API_KEY": "sk-demo", "D1V_PAI_BASE_URL": "https://pai.d1v.ai/v1",
                   "DATABASE_URL": "postgres://demo", "STRIPE_PUBLISHABLE_KEY": "pk_demo", "PUBLIC_SITE_URL": "http://localhost:3000"],
            docsRoot: ["PUBLIC_SITE_URL": "http://localhost:4321", "ALGOLIA_APP_ID": "demo"],
        ]

        let a = Self.checkoutSession
        let explore = ["main", "explore#2"]
        let diff = """
        --- a/src/lib/components/PayButtons.svelte
        +++ b/src/lib/components/PayButtons.svelte
        @@ -1,6 +1,22 @@
         <script lang="ts">
           import { PaymentElement } from 'svelte-stripe'
        +  import { PaymentRequestButton } from 'svelte-stripe'
        +  export let paymentRequest
        -  export let compact = false
        +  export let compact = true
         </script>
        +
        +{#if paymentRequest}
        +  <PaymentRequestButton {paymentRequest} on:paymentmethod />
        +{/if}
        """
        var checkout: [LocalEvent.Draft] = [
            .init(at: now - 40 * minute, body: .message(source: .user, text: "Add Apple Pay to the checkout page and make sure the tests still pass.")),
            .init(at: now - 40 * minute, body: .turnStarted(turnId: "t1")),
            .init(at: now - 39 * minute, body: .reasoning(turnId: "t1", text: "Checkout renders a Stripe Payment Element. Apple Pay needs a payment request button and a domain association file, so I'll map the payment code first.")),
            .init(at: now - 39 * minute, body: .toolCall(turnId: "t1", callId: "c1", name: "read_file", arguments: ["path": "src/routes/checkout/+page.svelte"])),
            .init(at: now - 39 * minute, body: .toolResult(turnId: "t1", callId: "c1", status: .ok, output: "142 lines", detail: nil)),
            // The step list: shown once, where the turn first wrote it, and timed from its updates.
            .init(at: now - 39 * minute, body: .todo(turnId: "t1", items: [
                LocalTodoItem(content: "Read the checkout flow", status: .inProgress),
                LocalTodoItem(content: "Add the Apple Pay button", status: .pending),
                LocalTodoItem(content: "Create the payment request on the server", status: .pending),
                LocalTodoItem(content: "Run the payment tests", status: .pending),
            ])),
            .init(at: now - 38 * minute, body: .toolCall(turnId: "t1", callId: "c2", name: "start_task", arguments: ["kind": "dev_server", "command": "pnpm dev"])),
            .init(at: now - 38 * minute, body: .toolResult(turnId: "t1", callId: "c2", status: .ok, output: "Started task_dev_shop on :3000", detail: ["task_id": "task_dev_shop"])),
            // A subagent started earlier reports back as a background result.
            .init(at: now - 38 * minute, body: .message(source: .system, text: """
            <background-result task_id="task_stripe_check" agent="explore#1" status="completed">
            The shop pins `stripe@14.21.0` and `svelte-stripe@1.1.3`. Both support the **Payment Request Button**, \
            so Apple Pay needs no dependency upgrade.

            Apple Pay on the web also needs `/.well-known/apple-developer-merchantid-domain-association`, which is not in `static/` yet.
            </background-result>
            """)),
            .init(at: now - 37 * minute, body: .toolCall(turnId: "t1", callId: "c3", name: "spawn_agent", arguments: ["agent": "explore", "brief": "Map every code path that creates a payment intent."])),
            .init(at: now - 37 * minute, body: .toolResult(turnId: "t1", callId: "c3", status: .ok, output: "explore#2 started", detail: ["task_id": "task_explore"])),
            .init(at: now - 36 * minute, agentPath: explore, body: .toolCall(turnId: "t1", callId: "c4", name: "run", arguments: ["command": "pnpm vitest --watch src/lib/payments"])),
            .init(at: now - 36 * minute, agentPath: explore, body: .toolResult(turnId: "t1", callId: "c4", status: .ok, output: "Started task_vitest", detail: ["task_id": "task_vitest"])),
            .init(at: now - 30 * minute, agentPath: explore, body: .assistantText(turnId: "t1", text: "Found three places that create a payment intent:\n\n1. `src/routes/checkout/+page.server.ts` (card)\n2. `src/routes/api/intent/+server.ts` (used by the mobile web flow)\n3. `src/lib/payments/subscription.ts` (gift subscriptions)\n\nOnly the first one is on the checkout page.")),
            .init(at: now - 12 * minute, body: .todo(turnId: "t1", items: [
                LocalTodoItem(content: "Read the checkout flow", status: .completed),
                LocalTodoItem(content: "Add the Apple Pay button", status: .inProgress),
                LocalTodoItem(content: "Create the payment request on the server", status: .pending),
                LocalTodoItem(content: "Run the payment tests", status: .pending),
            ])),
            .init(at: now - 12 * minute, body: .taskNote(taskId: "task_build", text: "`pnpm build` succeeded in 41s.")),
            .init(at: now - 2 * minute, body: .assistantText(turnId: "t1", text: "The checkout only uses the **card** path, so Apple Pay goes next to the Payment Element. I'll add a `PaymentRequestButton` that only shows when the browser supports it.")),
            .init(at: now - 2 * minute, body: .toolCall(turnId: "t1", callId: "c5", name: "edit_file", arguments: ["path": "src/lib/components/PayButtons.svelte"])),
            .init(at: now - 1 * minute, body: .approvalRequested(turnId: "t1", approval: LocalApproval(
                id: "ap_1", callId: "c5", tool: "edit_file", summary: "Edit PayButtons.svelte (+11 −1)",
                subject: "src/lib/components/PayButtons.svelte", diff: diff, grantPattern: "src/lib/**"))),
        ]
        events[a] = LocalEvent.number(&checkout, sessionId: a)

        let b = Self.docsSession
        let docsDiff = """
        --- a/docs/guide/install.md
        +++ b/docs/guide/install.md
        @@ -12,7 +12,7 @@
         ## Requirements
        -See [the setup page](../setup.html) for Node versions.
        +See [the setup page](./setup.md) for Node versions.
        """
        var docs: [LocalEvent.Draft] = [
            .init(at: now - 180 * minute, body: .message(source: .user, text: "Set up the docs site with Astro Starlight.")),
            .init(at: now - 150 * minute, body: .assistantText(turnId: "t0", text: "The Starlight site is set up under `docs/`.")),
            .init(at: now - 60 * minute, body: .compacted(throughSeq: 2, summary: "Set up Astro Starlight under docs/, with the guide and API sections.")),
            .init(at: now - 50 * minute, body: .message(source: .user, text: "Fix the broken links in the docs and tell me what's left.")),
            .init(at: now - 50 * minute, body: .turnStarted(turnId: "t1")),
            .init(at: now - 49 * minute, body: .toolCall(turnId: "t1", callId: "d1", name: "run", arguments: ["command": "pnpm markdownlint docs"])),
            .init(at: now - 48 * minute, body: .toolResult(turnId: "t1", callId: "d1", status: .error,
                                                          output: "docs/guide/install.md:14 MD042/no-empty-links\ndocs/guide/deploy.md:3 MD025/single-title", detail: ["task_id": "task_lint"])),
            .init(at: now - 40 * minute, body: .toolCall(turnId: "t1", callId: "d2", name: "edit_file", arguments: ["path": "docs/guide/install.md"])),
            .init(at: now - 40 * minute, body: .toolResult(turnId: "t1", callId: "d2", status: .ok, output: "Edited docs/guide/install.md",
                                                          detail: ["path": "docs/guide/install.md", "diff": .string(docsDiff)])),
            .init(at: now - 30 * minute, body: .assistantText(turnId: "t1", text: "Fixed six broken links in the install and deploy guides. The preview server is still running on port 4321.")),
            .init(at: now - 25 * minute, body: .turnFinished(turnId: "t1", outcome: .completed, wrapUp: LocalWrapUp(
                recap: "Six broken links are fixed and the preview on :4321 shows the new pages. `markdownlint` still reports two heading warnings that I did not touch.",
                ask: "Should I fix the heading warnings too?", actions: ["Fix the warnings", "Leave them"]),
                usage: LocalUsage(inputTokens: 48_200, outputTokens: 3_100, cachedTokens: 31_000))),
        ]
        events[b] = LocalEvent.number(&docs, sessionId: b)

        events[Self.exploreSession] = [LocalEvent(sessionId: Self.exploreSession, seq: 1, at: now - 37 * minute,
                                                  body: .message(source: .session(sessionId: a), text: "Map every code path that creates a payment intent."))]
        // A question answered after a run of reads and searches (shown as one collapsed step
        // group), then a turn still exploring (a live group).
        let second: LocalMillis = 1_000
        let asked = now - 215 * minute
        // A turn still running: its step group ticks.
        let started = now - 95 * second
        let metadataError = "error: failed to load manifest for workspace member `/Users/avery/code/bloom-cli/xtask`\n\nCaused by:\n  failed to read `xtask/Cargo.toml`: No such file or directory (os error 2)"
        var release: [LocalEvent.Draft] = [
            .init(at: asked, body: .message(source: .user, text: "What is this project?")),
            .init(at: asked, body: .turnStarted(turnId: "t0")),
            .init(at: asked + 3 * second, body: .reasoning(turnId: "t0", text: "I'll look at the top of the repository and its docs before answering.")),
            .init(at: asked + 4 * second, body: .toolCall(turnId: "t0", callId: "r1", name: "read", arguments: ["path": "."])),
            .init(at: asked + 4 * second, body: .toolResult(turnId: "t0", callId: "r1", status: .ok,
                                                            output: "Cargo.toml\nREADME.md\ndocs/\nsrc/\ntests/", detail: nil)),
            .init(at: asked + 5 * second, body: .toolCall(turnId: "t0", callId: "r2", name: "glob", arguments: ["pattern": "**/*.md", "path": "."])),
            .init(at: asked + 5 * second, body: .toolResult(turnId: "t0", callId: "r2", status: .ok,
                                                            output: "README.md\ndocs/CLOUD_FUNCTION_DESIGN.md\ndocs/CLOUD_FUNCTION_DESIGN.zh-CN.md\ndocs/RELEASE.md", detail: nil)),
            .init(at: asked + 5 * second, body: .toolCall(turnId: "t0", callId: "r3", name: "glob", arguments: ["pattern": "src/**/*.rs"])),
            .init(at: asked + 6 * second, body: .toolResult(turnId: "t0", callId: "r3", status: .ok,
                                                            output: "src/main.rs\nsrc/deploy.rs\nsrc/functions.rs", detail: nil)),
            .init(at: asked + 9 * second, body: .reasoning(turnId: "t0", text: "The design docs describe the product; reading the English one is enough.")),
            .init(at: asked + 10 * second, body: .toolCall(turnId: "t0", callId: "r4", name: "read", arguments: ["path": "docs/CLOUD_FUNCTION_DESIGN.md"])),
            .init(at: asked + 10 * second, body: .toolResult(turnId: "t0", callId: "r4", status: .ok,
                                                             output: "# Cloud functions\n\nbloom deploys TypeScript functions to the edge with one command.\n", detail: nil)),
            .init(at: asked + 11 * second, body: .toolCall(turnId: "t0", callId: "r5", name: "grep", arguments: ["pattern": "fn main", "path": "src"])),
            .init(at: asked + 11 * second, body: .toolResult(turnId: "t0", callId: "r5", status: .ok, output: "src/main.rs:12:fn main() {", detail: nil)),
            .init(at: asked + 12 * second, body: .toolCall(turnId: "t0", callId: "r6", name: "shell",
                                                           arguments: ["command": "cargo metadata --no-deps --format-version 1", "description": "List workspace crates"])),
            .init(at: asked + 13 * second, body: .toolResult(turnId: "t0", callId: "r6", status: .error, output: metadataError, detail: nil)),
            .init(at: asked + 14 * second, body: .toolCall(turnId: "t0", callId: "r7", name: "shell", arguments: ["command": "ls -la && head -20 Cargo.toml"])),
            .init(at: asked + 14 * second, body: .toolResult(turnId: "t0", callId: "r7", status: .ok,
                                                             output: "[package]\nname = \"bloom-cli\"\nversion = \"0.9.2\"\nedition = \"2021\"", detail: nil)),
            .init(at: asked + 18 * second, body: .assistantText(turnId: "t0", text: "**bloom-cli** is the command-line tool for Bloom: it builds TypeScript cloud functions and deploys them to the edge (`bloom deploy`). The Rust sources are in `src/`, and `docs/CLOUD_FUNCTION_DESIGN.md` explains the design.")),
            .init(at: asked + 18 * second, body: .turnFinished(turnId: "t0", outcome: .completed, wrapUp: nil,
                                                               usage: LocalUsage(inputTokens: 22_000, outputTokens: 900, cachedTokens: 12_000))),
            .init(at: started, body: .message(source: .user, text: "The release build takes six minutes. Make it faster.")),
            .init(at: started, body: .turnStarted(turnId: "t1")),
            .init(at: started + 2 * second, body: .reasoning(turnId: "t1", text: "Check the release profile and where the time goes.")),
            .init(at: started + 3 * second, body: .toolCall(turnId: "t1", callId: "r8", name: "read", arguments: ["path": "Cargo.toml"])),
            .init(at: started + 3 * second, body: .toolResult(turnId: "t1", callId: "r8", status: .ok, output: "[profile.release]\nlto = \"fat\"\ncodegen-units = 1", detail: nil)),
            .init(at: started + 4 * second, body: .toolCall(turnId: "t1", callId: "r9", name: "shell", arguments: ["command": "cargo build --release --timings"])),
        ]
        events[Self.releaseSession] = LocalEvent.number(&release, sessionId: Self.releaseSession)
        events[Self.emailsSession] = []
        for index in sessions.indices {
            sessions[index].lastSeq = UInt64(events[sessions[index].id]?.count ?? 0)
        }

        tasks = [
            LocalTaskInfo(id: "task_dev_shop", kind: .devServer, title: "pnpm dev", origin: LocalOrigin(sessionId: a, turnId: "t1"),
                          command: "pnpm dev --port 3000", cwd: "/Users/avery/code/bloom-shop", state: .running, pid: 48211,
                          ports: [3000, 24678], cpu: 6.5, rss: 312_000_000, wake: .none, lifetime: .session,
                          createdAt: now - 38 * minute, startedAt: now - 38 * minute),
            LocalTaskInfo(id: "task_vitest", kind: .shell, title: "Payment tests (watch)", origin: LocalOrigin(sessionId: a, turnId: "t1", agentPath: explore),
                          command: "pnpm vitest --watch src/lib/payments", cwd: "/Users/avery/code/bloom-shop", state: .running, pid: 48390,
                          cpu: 1.2, rss: 188_000_000, wake: .origin, lifetime: .turn, createdAt: now - 36 * minute, startedAt: now - 36 * minute),
            LocalTaskInfo(id: "task_explore", kind: .subagent, title: "explore#2 · map payment intents", origin: LocalOrigin(sessionId: a, turnId: "t1"),
                          state: .running, cpu: 0, rss: 0, wake: .origin, lifetime: .turn,
                          createdAt: now - 37 * minute, startedAt: now - 37 * minute),
            LocalTaskInfo(id: "task_build", kind: .build, title: "pnpm build", origin: LocalOrigin(sessionId: a, turnId: "t1"),
                          command: "pnpm build", cwd: "/Users/avery/code/bloom-shop", state: .succeeded, exitCode: 0, pid: 48102,
                          wake: .origin, lifetime: .turn, createdAt: now - 13 * minute, startedAt: now - 13 * minute, endedAt: now - 12 * minute),
            LocalTaskInfo(id: "task_dev_docs", kind: .devServer, title: "astro dev", origin: LocalOrigin(sessionId: b, turnId: "t1"),
                          command: "pnpm astro dev", cwd: "/Users/avery/code/bloom-docs", state: .running, pid: 47002,
                          ports: [4321], cpu: 0.8, rss: 146_000_000, wake: .none, lifetime: .pinned,
                          createdAt: now - 49 * minute, startedAt: now - 49 * minute),
            LocalTaskInfo(id: "task_lint", kind: .shell, title: "markdownlint docs", origin: LocalOrigin(sessionId: b, turnId: "t1"),
                          command: "pnpm markdownlint docs", cwd: "/Users/avery/code/bloom-docs", state: .failed, exitCode: 1, pid: 46990,
                          wake: .session(sessionId: a), lifetime: .turn, createdAt: now - 49 * minute, startedAt: now - 49 * minute, endedAt: now - 48 * minute),
        ]
        outputs = [
            "task_dev_shop": "  VITE v5.4.2  ready in 812 ms\n\n  ➜  Local:   http://localhost:3000/\n  ➜  Network: use --host to expose\n",
            "task_vitest": " DEV  v2.0.5 /Users/avery/code/bloom-shop\n\n ✓ src/lib/payments/intent.test.ts (6 tests) 41ms\n ✓ src/lib/payments/subscription.test.ts (4 tests) 22ms\n\n Test Files  2 passed (2)\n      Tests  10 passed (10)\n",
            "task_explore": "Reading src/routes/checkout/+page.server.ts\nReading src/routes/api/intent/+server.ts\nReading src/lib/payments/subscription.ts\n",
            "task_build": "vite v5.4.2 building SSR bundle for production...\n✓ 412 modules transformed.\n✓ built in 41.02s\n",
            "task_dev_docs": " astro  v4.15.1 ready in 455 ms\n\n┃ Local    http://localhost:4321/\n",
            "task_lint": "docs/guide/install.md:14 MD042/no-empty-links No empty links\ndocs/guide/deploy.md:3 MD025/single-title Multiple top-level headings\n",
        ]
    }

    // MARK: - Requests

    private func handle(_ line: String, from transport: ScriptedLocalTransport) -> [String] {
        let data = Data(line.utf8)
        guard case let .request(id, method)? = try? LocalFrame.classify(data) else { return [] }
        received.append((method, data))
        func reply<R: Encodable>(_ result: R) -> [String] { (try? LocalFrameEncoder.response(id: id, result: result)).map { [$0] } ?? [] }
        func fail(_ code: LocalErrorCode, _ message: String) -> [String] {
            (try? LocalFrameEncoder.errorResponse(id: id, error: LocalRPCError(code: code, message: message))).map { [$0] } ?? []
        }
        func params<P: Decodable>(_ type: P.Type) -> P? { try? LocalParams<P>.decode(data) }
        let now = Self.now()

        switch method {
        case LocalMethod.hello:
            return reply(LocalHelloResult(protocol: LocalProtocol.version, daemonVersion: "0.1.0-demo", pid: 4242))
        case "remote.self":
            // `-demoRemoteAccess view|full` shows what another level allows.
            let access = UserDefaults.standard.string(forKey: "demoRemoteAccess").flatMap(RemoteAccess.init(rawValue:)) ?? .control
            return reply(RemoteSelfInfo(access: access, name: "MacBook Pro", platform: "macos"))
        case LocalMethod.sessionsList:
            let includeArchived = params(LocalSessionsListParams.self)?.includeArchived ?? false
            return reply(LocalSessionsListResult(sessions: sessions.filter { includeArchived || $0.state != .archived }))
        case LocalMethod.sessionsGet:
            guard let ref = params(LocalSessionRef.self), let session = sessions.first(where: { $0.id == ref.sessionId }) else { return fail(.notFound, "no such session") }
            return reply(LocalSessionsGetResult(session: session, liveText: ""))
        case LocalMethod.sessionsCreate:
            guard let create = params(LocalSessionsCreateParams.self) else { return fail(.invalidParams, "cwd is required") }
            if create.worktree == true, !isGitRepository(create.cwd) {
                return fail(.invalidParams, "\(create.cwd) is not a git repository, so the session cannot have a worktree")
            }
            counter += 1
            let folder = (create.cwd as NSString).lastPathComponent
            let cwd = create.worktree == true ? create.cwd + "/.d1v/worktrees/ses-\(counter)" : create.cwd
            let session = LocalSessionInfo(id: "ses_\(counter)", title: create.title ?? Self.placeholderTitle, cwd: cwd,
                                           state: .idle, preset: create.preset, engine: create.engine, provider: create.provider,
                                           model: create.model ?? "d1v-coder",
                                           color: UInt8((sessions.count * 5) % 12), lastSeq: 0, createdAt: now, updatedAt: now,
                                           titleSource: create.title == nil ? .placeholder : .user, projectRoot: create.cwd,
                                           branch: create.worktree == true ? "d1v/ses-\(counter)" : (isGitRepository(create.cwd) ? "main" : nil),
                                           effort: create.effort, worktree: create.worktree == true, reportTo: create.reportTo)
            sessions.append(session)
            events[session.id] = []
            if let parent = create.reportTo {
                // A linked subtask starts with a note for the model, as with the daemon.
                events[session.id] = [LocalEvent(sessionId: session.id, seq: 1, at: now, body: .message(
                    source: .system, text: "You were started by session \(parent) as a subtask. Send your result there with session_send when done."))]
                sessions[sessions.count - 1].lastSeq = 1
            }
            broadcast(LocalNotificationMethod.sessionChanged, sessions[sessions.count - 1])
            if create.title == nil {
                // Placeholder, then a quick guess from the folder, then the generated title.
                let generation = nextTitleGeneration(session.id)
                retitle(session.id, generation: generation, after: titleDelay / 3, to: "Work in \(folder)", emoji: nil)
                retitle(session.id, generation: generation, after: titleDelay, to: "Get \(folder) running", emoji: "🚀")
            }
            return reply(sessions[sessions.count - 1])
        case LocalMethod.sessionsSend:
            guard let send = params(LocalSessionsSendParams.self), let session = sessions.first(where: { $0.id == send.sessionId }) else { return fail(.notFound, "no such session") }
            guard supportsInbox else {
                queue.async { self.runReply(to: send) }
                return reply(LocalEmpty())
            }
            counter += 1
            let inboxId = "inb_\(counter)"
            // Like the daemon, a queued message waits for the running turn to end. (A session
            // waiting for an approval answers at once here, as the demo always did.)
            if session.state == .running, send.delivery == .queue {
                inbox[send.sessionId, default: []].append(LocalInboxEntry(
                    id: inboxId, text: send.text, delivery: .queue, source: .user, createdAt: now,
                    attachments: send.attachments, mentions: send.mentions))
                broadcastInbox(send.sessionId)
            } else {
                queue.async { self.runReply(to: send) }
            }
            return reply(LocalSessionsSendResult(inboxId: inboxId))
        case LocalMethod.inboxList where supportsInbox:
            guard let ref = params(LocalSessionRef.self), sessions.contains(where: { $0.id == ref.sessionId }) else { return fail(.notFound, "no such session") }
            return reply(LocalInboxListResult(items: inbox[ref.sessionId] ?? []))
        case LocalMethod.inboxCancel where supportsInbox:
            guard let ref = params(LocalInboxItemRef.self), let index = inbox[ref.sessionId]?.firstIndex(where: { $0.id == ref.id }),
                  let item = inbox[ref.sessionId]?.remove(at: index) else { return fail(.notFound, "pending message is gone") }
            broadcastInbox(ref.sessionId)
            return reply(item)
        case LocalMethod.inboxPromote where supportsInbox:
            guard let ref = params(LocalInboxItemRef.self), let index = inbox[ref.sessionId]?.firstIndex(where: { $0.id == ref.id }),
                  var item = inbox[ref.sessionId]?.remove(at: index) else { return fail(.notFound, "pending message is gone") }
            item.delivery = .steer
            // The running turn reads it now (the demo's steer), then the list goes without it.
            queue.async { self.runReply(to: Self.params(of: item, in: ref.sessionId)) { self.broadcastInbox(ref.sessionId) } }
            return reply(item)
        case LocalMethod.sessionsInterrupt:
            guard let ref = params(LocalSessionRef.self) else { return fail(.invalidParams, "session_id") }
            queue.async {
                self.emit(ref.sessionId, .turnFinished(turnId: self.currentTurn(ref.sessionId), outcome: .interrupted, wrapUp: nil, usage: LocalUsage()))
                self.setState(ref.sessionId, .idle)
            }
            return reply(LocalEmpty())
        case LocalMethod.sessionsArchive:
            guard let ref = params(LocalSessionRef.self) else { return fail(.invalidParams, "session_id") }
            queue.async { self.setState(ref.sessionId, .archived) }
            // A worktree session's worktree is kept, as if it had uncommitted changes.
            if let session = sessions.first(where: { $0.id == ref.sessionId }), session.worktree {
                return reply(DemoArchiveReply(worktreeKept: true, path: session.cwd, reason: "it has uncommitted changes"))
            }
            return reply(LocalEmpty())
        case LocalMethod.sessionsUpdate:
            if let updateRefusal { return fail(.unavailable, updateRefusal) }
            guard let update = params(LocalSessionsUpdateParams.self), let index = sessions.firstIndex(where: { $0.id == update.sessionId }) else { return fail(.notFound, "no such session") }
            if let title = update.title {
                sessions[index].title = title
                sessions[index].titleSource = .user
            }
            if let emoji = update.emoji { sessions[index].emoji = emoji }
            if let preset = update.preset { sessions[index].preset = preset }
            if let provider = update.provider { sessions[index].provider = provider.isEmpty ? nil : provider }
            if let model = update.model { sessions[index].model = model }
            if let effort = update.effort { sessions[index].effort = effort }
            if let plan = update.plan { sessions[index].plan = plan }
            sessions[index].updatedAt = now
            broadcast(LocalNotificationMethod.sessionChanged, sessions[index])
            return reply(sessions[index])
        case LocalMethod.eventsSubscribe:
            let subscribe = params(LocalEventsSubscribeParams.self) ?? LocalEventsSubscribeParams()
            var lines = reply(LocalEmpty())
            if let sessionId = subscribe.sessionId {
                for event in events[sessionId] ?? [] where event.seq > subscribe.afterSeq {
                    if let line = try? LocalFrameEncoder.notification(method: LocalNotificationMethod.event, params: event) { lines.append(line) }
                }
            }
            return lines
        case LocalMethod.eventsList:
            guard let list = params(LocalEventsListParams.self) else { return fail(.invalidParams, "session_id") }
            let limit = Int(min(max(list.limit, 1), 500))
            let after = (events[list.sessionId] ?? []).filter { $0.seq > list.afterSeq }
            return reply(LocalEventsListResult(events: Array(after.prefix(limit)), hasMore: after.count > limit))
        case LocalMethod.approvalsRespond:
            guard let answer = params(LocalApprovalsRespondParams.self) else { return fail(.invalidParams, "approval_id") }
            queue.async { self.runApproval(answer) }
            return reply(LocalEmpty())
        case LocalMethod.tasksList:
            let list = params(LocalTasksListParams.self) ?? LocalTasksListParams()
            return reply(LocalTasksListResult(tasks: tasks.filter { task in
                (list.sessionId == nil || task.origin.sessionId == list.sessionId) && (list.kind == nil || task.kind == list.kind)
                    && (list.state == nil || task.state == list.state) && (list.includeFinished || !task.state.isTerminal)
            }))
        case LocalMethod.tasksGet:
            guard let ref = params(LocalTaskRef.self), let task = tasks.first(where: { $0.id == ref.taskId }) else { return fail(.notFound, "no such task") }
            return reply(task)
        case LocalMethod.tasksStop:
            guard let ref = params(LocalTaskRef.self), let task = tasks.first(where: { $0.id == ref.taskId }) else { return fail(.notFound, "no such task") }
            guard !task.state.isTerminal else { return fail(.conflict, "task already finished") }
            queue.async { self.finish(ref.taskId, state: .stopped, exitCode: nil) }
            return reply(LocalEmpty())
        case LocalMethod.tasksStopSession:
            guard let ref = params(LocalSessionRef.self) else { return fail(.invalidParams, "session_id") }
            let ids = tasks.filter { $0.origin.sessionId == ref.sessionId && !$0.state.isTerminal }.map(\.id)
            queue.async { ids.forEach { self.finish($0, state: .stopped, exitCode: nil) } }
            return reply(LocalEmpty())
        case LocalMethod.tasksRestart:
            guard let ref = params(LocalTaskRef.self), let index = tasks.firstIndex(where: { $0.id == ref.taskId }) else { return fail(.notFound, "no such task") }
            tasks[index].state = .running
            tasks[index].startedAt = now
            tasks[index].endedAt = nil
            tasks[index].exitCode = nil
            tasks[index].pid = Int32(50_000 + counter)
            counter += 1
            outputs[ref.taskId, default: ""] += "\n— restarted —\n"
            broadcast(LocalNotificationMethod.taskChanged, tasks[index])
            return reply(LocalEmpty())
        case LocalMethod.tasksTail:
            guard let tail = params(LocalTasksTailParams.self) else { return fail(.invalidParams, "task_id") }
            let bytes = Array((outputs[tail.taskId] ?? "").utf8)
            let start: Int
            if let offset = tail.offset { start = min(Int(offset), bytes.count) } else { start = max(0, bytes.count - Int(max(tail.maxBytes, 1))) }
            return reply(LocalTasksTailResult(text: String(decoding: bytes[start...], as: UTF8.self), nextOffset: UInt64(bytes.count)))
        case LocalMethod.tasksPin:
            guard let pin = params(LocalTasksPinParams.self), let index = tasks.firstIndex(where: { $0.id == pin.taskId }) else { return fail(.notFound, "no such task") }
            tasks[index].lifetime = pin.pinned ? .pinned : .session
            broadcast(LocalNotificationMethod.taskChanged, tasks[index])
            return reply(LocalEmpty())
        case LocalMethod.grantsList:
            return reply(LocalGrantsListResult(grants: []))
        case LocalMethod.grantsRevoke, LocalMethod.providersRegister:
            return reply(LocalEmpty())
        case LocalMethod.modelsList:
            return reply(modelCatalog(cwd: params(LocalModelsListParams.self)?.cwd))
        case LocalMethod.envStatus:
            guard let status = params(LocalEnvStatusParams.self) else { return fail(.invalidParams, "cwd is required") }
            return reply(envStatus(status.cwd))
        case LocalMethod.envMerge:
            guard let merge = params(LocalEnvMergeParams.self) else { return fail(.invalidParams, "cwd and variables are required") }
            var file = envFiles[merge.cwd] ?? [:]
            var result = LocalEnvMergeResult()
            // The daemon's rules: fill adds missing keys and fills empty ones (reported as replaced);
            // replace overwrites differing values. Everything else is kept.
            for variable in merge.variables {
                switch file[variable.key] {
                case nil:
                    result.added.append(variable.key)
                case .some("") where merge.mode == .fill, .some(_) where merge.mode == .replace && file[variable.key] != variable.value:
                    result.replaced.append(variable.key)
                default:
                    continue
                }
                file[variable.key] = variable.value
            }
            let changed = Set(result.added + result.replaced)
            result.kept = file.keys.sorted().filter { !changed.contains($0) }
            envFiles[merge.cwd] = file
            return reply(result)
        case LocalMethod.accountStatus:
            return reply(LocalAccountStatus(defaultEnv: defaultEnv))
        case LocalMethod.accountSetDefaultEnv:
            guard let set = params(LocalSetDefaultEnvParams.self), !set.projectId.isEmpty, !set.paiApiKey.isEmpty else {
                return fail(.invalidParams, "project_id and pai_api_key are required")
            }
            defaultEnv = LocalDefaultEnv(projectId: set.projectId, baseURL: set.baseURL)
            return reply(LocalAccountEmptyParams())
        case LocalMethod.accountClearDefaultEnv:
            defaultEnv = nil
            return reply(LocalAccountEmptyParams())
        case LocalMethod.filesSearch:
            guard let search = params(LocalFilesSearchParams.self) else { return fail(.invalidParams, "cwd is required") }
            return reply(Self.searchFiles(search))
        case LocalMethod.commandsList:
            return reply(LocalCommandsListResult(commands: Self.customCommands))
        case LocalMethod.commandsExpand:
            guard let expand = params(LocalCommandsExpandParams.self) else { return fail(.invalidParams, "name is required") }
            guard let text = Self.expand(expand) else { return fail(.notFound, "no command /\(expand.name)") }
            return reply(LocalCommandsExpandResult(text: text))
        case LocalMethod.sessionsFork:
            guard let fork = params(LocalSessionsForkParams.self), let source = sessions.first(where: { $0.id == fork.sessionId }) else {
                return fail(.notFound, "no such session")
            }
            return reply(derive(from: source, title: fork.title ?? "\(source.title) (fork)", now: now,
                                note: "This session was forked from \(source.id) \"\(source.title)\". You can message it with session_send.") {
                $0.forkedFrom = source.id
            })
        case LocalMethod.sessionsSide:
            guard let side = params(LocalSessionsSideParams.self), let parent = sessions.first(where: { $0.id == side.sessionId }) else {
                return fail(.notFound, "no such session")
            }
            let question = side.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !question.isEmpty else { return fail(.invalidParams, "text is empty") }
            let session = derive(from: parent, title: String(question.prefix(60)), now: now,
                                 note: "This is a side question about session \(parent.id) \"\(parent.title)\". Answer it; you cannot change files.") {
                $0.sideOf = parent.id
                $0.preset = .readOnly
            }
            if question.lowercased().contains("check status") {
                queue.async { self.runSideApproval(sessionId: session.id, question: question) }
            } else {
                queue.async { self.runReply(to: LocalSessionsSendParams(sessionId: session.id, text: question), answer: Self.sideAnswer) }
            }
            return reply(session)
        case LocalMethod.sessionsRewind:
            guard let rewind = params(LocalSessionsRewindParams.self) else { return fail(.invalidParams, "through_seq is required") }
            guard let session = sessions.first(where: { $0.id == rewind.sessionId }) else { return fail(.notFound, "no such session") }
            if session.parentId != nil || session.sideOf != nil {
                return fail(.invalidParams, "only a main session can be rewound")
            }
            if session.state == .running || session.state == .waiting {
                return fail(.conflict, "the session is in the middle of a turn; rewind it when the turn ends")
            }
            let log = events[rewind.sessionId] ?? []
            guard rewind.throughSeq < UInt64(log.count) else { return fail(.invalidParams, "nothing to rewind: the log ends at \(log.count)") }
            let scope = supportsFileRewind ? rewind.restore ?? .conversation : .conversation
            if scope == .files, fileRewind.files.isEmpty { return fail(.invalidParams, "no file can be restored") }
            if scope.includesConversation { emit(rewind.sessionId, .rewound(throughSeq: rewind.throughSeq)) }
            if scope.includesFiles, !fileRewind.files.isEmpty || !fileRewind.skipped.isEmpty {
                emit(rewind.sessionId, .filesRestored(LocalFilesRestored(restoreId: "restore_\(log.count)", throughSeq: rewind.throughSeq,
                                                                         conversation: scope == .both, report: fileRewind)))
            }
            guard let appended = events[rewind.sessionId]?.dropFirst(log.count).first else { return fail(.internal, "not appended") }
            return reply(LocalSessionsRewindResult(event: appended, files: scope.includesFiles ? fileRewind : nil))
        case LocalMethod.sessionsRewindPreview where supportsFileRewind:
            guard let preview = params(LocalSessionsRewindPreviewParams.self) else { return fail(.invalidParams, "through_seq is required") }
            guard sessions.contains(where: { $0.id == preview.sessionId }) else { return fail(.notFound, "no such session") }
            return reply(LocalSessionsRewindPreview(throughSeq: preview.throughSeq, files: fileRewind))
        case LocalMethod.sessionsCompact:
            guard let ref = params(LocalSessionRef.self), sessions.contains(where: { $0.id == ref.sessionId }) else { return fail(.notFound, "no such session") }
            let through = UInt64(events[ref.sessionId]?.count ?? 0)
            guard through > 0 else { return fail(.conflict, "nothing to compact") }
            queue.async {
                self.emit(ref.sessionId, .compacted(throughSeq: through, summary: "The conversation so far, summarized: Apple Pay was added to checkout and the payment tests pass."))
            }
            return reply(LocalEmpty())
        case "chrome.status" where supportsBrowser:
            // The extension "connects" by the first read after Connect.
            if let name = connectingBrowser, !connectedBrowsers.contains(name) { connectedBrowsers.append(name) }
            connectingBrowser = nil
            return reply(browserStatus())
        case "chrome.connect" where supportsBrowser:
            let id = params(LocalBrowserConnectParams.self)?.browser
            connectingBrowser = browserStatus().browsers.first { id == nil || $0.id == id }?.name
            return reply(browserStatus())
        case "usage.list":
            return reply(["providers": DemoAgentUsage.all])
        default:
            if supportsRemote, method.hasPrefix("remote."), let lines = handleRemote(method, data, id: id) { return lines }
            return fail(.methodNotFound, method)
        }
    }

    private func browserStatus() -> LocalBrowserStatus {
        let browsers = [("chrome", "Google Chrome"), ("edge", "Microsoft Edge")].map { id, name in
            LocalBrowserStatus.Browser(id: id, name: name, installed: true, registered: connectedBrowsers.contains(name))
        }
        return LocalBrowserStatus(browsers: browsers, connected: connectedBrowsers, storeURL: nil,
                                  extensionPath: "/Applications/D1V.app/Contents/Resources/chrome-extension")
    }

    // MARK: - Session options

    /// What `sessions.archive` answers when it kept a worktree.
    private struct DemoArchiveReply: Encodable {
        let worktreeKept: Bool
        let path: String
        let reason: String
        enum CodingKeys: String, CodingKey {
            case path, reason
            case worktreeKept = "worktree_kept"
        }
    }

    private func envStatus(_ cwd: String) -> LocalEnvStatus {
        guard let file = envFiles[cwd] else { return LocalEnvStatus(envFile: false) }
        return LocalEnvStatus(envFile: true, projectId: file["D1V_PROJECT_ID"], hasPaiKey: file["D1V_PAI_API_KEY"] != nil, keys: file.keys.sorted())
    }

    /// A folder the demo treats as a repository: one of the scenario's projects, or a real one.
    private func isGitRepository(_ cwd: String) -> Bool {
        if sessions.contains(where: { ($0.projectRoot ?? $0.cwd) == cwd && $0.branch != nil }) { return true }
        return NewSessionFolders.isGitRepository(cwd)
    }

    /// Three providers: the folder's PAI key (available when its `.env` has one), an OpenRouter
    /// profile, and an Anthropic profile without a key.
    private func modelCatalog(cwd: String?) -> LocalModelsListResult {
        let folderKey = cwd.map { envStatus($0).hasPaiKey } ?? false
        // Without a key in the folder, the account's default environment stands in.
        let accountDefault = !folderKey && defaultEnv != nil
        let hasPai = folderKey || accountDefault
        let pai = LocalModelProvider(id: nil, name: "D1V PAI", kind: .pai, available: hasPai,
                                     reason: hasPai ? nil : "No D1V environment in this folder", protocol: .chat, accountDefault: accountDefault, models: [
                                         LocalModelInfo(id: "kimi-k2.6", name: "kimi-k2.6", supportsEffort: true),
                                         LocalModelInfo(id: "deepseek-v3.2", name: "DeepSeek V3.2", supportsEffort: true),
                                         LocalModelInfo(id: "d1v-coder", name: "d1v-coder"),
                                     ])
        let openRouter = LocalModelProvider(id: "openrouter", name: "OpenRouter", kind: .profile, protocol: .responses, models: [
            LocalModelInfo(id: "openai/gpt-5.1", name: "GPT-5.1", supportsEffort: true),
            LocalModelInfo(id: "qwen/qwen3-coder", name: "Qwen3 Coder"),
        ])
        let anthropic = LocalModelProvider(id: "work-anthropic", name: "Anthropic (work)", kind: .profile, available: false,
                                           reason: "ANTHROPIC_API_KEY is not set", protocol: .anthropic, models: [
                                               LocalModelInfo(id: "claude-sonnet-4-5", name: "Claude Sonnet 4.5", supportsEffort: true),
                                           ])
        let fallback = hasPai ? LocalModelDefault(provider: nil, model: "kimi-k2.6") : LocalModelDefault(provider: "openrouter", model: "openai/gpt-5.1")
        return LocalModelsListResult(providers: [pai, openRouter, anthropic], default: fallback)
    }

    // MARK: - Scripted agent (runs on `queue`)

    func broadcast<P: Encodable>(_ method: String, _ params: P) {
        guard let line = try? LocalFrameEncoder.notification(method: method, params: params) else { return }
        for connection in connections { connection.push(line) }
    }

    private func emit(_ sessionId: LocalSessionID, agentPath: [String] = ["main"], _ body: LocalEventBody) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionId }) else { return }
        let seq = UInt64((events[sessionId]?.count ?? 0) + 1)
        let event = LocalEvent(sessionId: sessionId, seq: seq, at: Self.now(), agentPath: agentPath, body: body)
        events[sessionId, default: []].append(event)
        sessions[index].lastSeq = seq
        sessions[index].updatedAt = event.at
        broadcast(LocalNotificationMethod.event, event)
    }

    private func setState(_ sessionId: LocalSessionID, _ state: LocalSessionState) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionId }) else { return }
        sessions[index].state = state
        sessions[index].updatedAt = Self.now()
        broadcast(LocalNotificationMethod.sessionChanged, sessions[index])
        // Messages queued during the turn start the next one.
        if state == .idle, !(inbox[sessionId] ?? []).isEmpty {
            queue.async { self.drainInbox(sessionId) }
        }
    }

    private func broadcastInbox(_ sessionId: LocalSessionID) {
        broadcast(LocalNotificationMethod.inboxChanged, LocalInboxChanged(sessionId: sessionId, items: inbox[sessionId] ?? []))
    }

    /// Starts a turn with every queued message of an idle session, as the daemon does.
    private func drainInbox(_ sessionId: LocalSessionID) {
        guard sessions.first(where: { $0.id == sessionId })?.state == .idle,
              let items = inbox.removeValue(forKey: sessionId), let first = items.first else { return }
        runReply(to: Self.params(of: first, in: sessionId), more: items.dropFirst().map { Self.params(of: $0, in: sessionId) }) {
            self.broadcastInbox(sessionId)
        }
    }

    private static func params(of item: LocalInboxEntry, in sessionId: LocalSessionID) -> LocalSessionsSendParams {
        LocalSessionsSendParams(sessionId: sessionId, text: item.text, delivery: item.delivery,
                                attachments: item.attachments, mentions: item.mentions)
    }

    private func currentTurn(_ sessionId: LocalSessionID) -> LocalTurnID {
        for event in (events[sessionId] ?? []).reversed() {
            if case .turnStarted(let turnId) = event.body { return turnId }
        }
        return "t1"
    }

    /// Plays steps one after another, `stepDelay` apart.
    private func play(_ steps: [() -> Void]) {
        for (index, step) in steps.enumerated() {
            queue.asyncAfter(deadline: .now() + stepDelay * Double(index), execute: step)
        }
    }

    private func stream(_ sessionId: LocalSessionID, turnId: LocalTurnID, text: String) -> [() -> Void] {
        var chunks: [String] = []
        var current = ""
        for word in text.split(separator: " ", omittingEmptySubsequences: false) {
            current += (current.isEmpty ? "" : " ") + word
            if current.count > 18 { chunks.append(current + " "); current = "" }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks.map { chunk in
            { self.broadcast(LocalNotificationMethod.streamDelta, LocalStreamDelta(sessionId: sessionId, turnId: turnId, text: chunk)) }
        }
    }

    /// Replaces a title the user has not written, `delay` from now, like the daemon's title generator.
    private func retitle(_ sessionId: LocalSessionID, generation: Int, after delay: TimeInterval, to title: String, emoji: String?) {
        queue.asyncAfter(deadline: .now() + delay) {
            guard self.titleGenerations[sessionId] == generation,
                  let index = self.sessions.firstIndex(where: { $0.id == sessionId }), self.sessions[index].titleSource != .user else { return }
            self.sessions[index].title = title
            self.sessions[index].titleSource = .auto
            if let emoji { self.sessions[index].emoji = emoji }
            self.sessions[index].updatedAt = max(self.sessions[index].updatedAt, Self.now())
            self.broadcast(LocalNotificationMethod.sessionChanged, self.sessions[index])
        }
    }

    private func nextTitleGeneration(_ sessionId: LocalSessionID) -> Int {
        titleGenerations[sessionId, default: 0] += 1
        return titleGenerations[sessionId, default: 0]
    }

    /// A title made from the first message: its first words, trimmed of trailing punctuation.
    static func generatedTitle(from text: String) -> String {
        let words = text.split(whereSeparator: \.isWhitespace).prefix(5).joined(separator: " ")
        let trimmed = words.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
        guard let first = trimmed.first else { return placeholderTitle }
        return first.uppercased() + trimmed.dropFirst()
    }

    /// The emoji the scripted title generator picks for a first message.
    static func generatedEmoji(from text: String) -> String {
        let lower = text.lowercased()
        if lower.contains("fix") || lower.contains("bug") || lower.contains("crash") { return "🐛" }
        if lower.contains("test") { return "✅" }
        if lower.contains("doc") || lower.contains("readme") { return "📝" }
        if lower.contains("fast") || lower.contains("slow") || lower.contains("speed") { return "⚡️" }
        return "✨"
    }

    /// A new session made from `source` (a fork or a side question), announced and returned.
    /// The source's history is copied (`seeded_through`), then `note` follows as a system message, as the daemon does.
    private func derive(from source: LocalSessionInfo, title: String, now: LocalMillis, note: String,
                        _ change: (inout LocalSessionInfo) -> Void) -> LocalSessionInfo {
        counter += 1
        var session = source
        session.id = "ses_\(counter)"
        session.title = title
        session.titleSource = .user
        session.state = .idle
        session.parentId = nil
        session.lastSeq = 0
        session.createdAt = now
        session.updatedAt = now
        session.color = UInt8((sessions.count * 5) % 12)
        change(&session)
        var history: [LocalEvent] = []
        for event in events[source.id] ?? [] where event.agentPath.count <= 1 {
            history.append(LocalEvent(sessionId: session.id, seq: UInt64(history.count + 1), at: event.at, agentPath: event.agentPath, body: event.body))
        }
        session.seededThrough = UInt64(history.count)
        history.append(LocalEvent(sessionId: session.id, seq: UInt64(history.count + 1), at: now, body: .message(source: .system, text: note)))
        session.lastSeq = UInt64(history.count)
        sessions.append(session)
        events[session.id] = history
        broadcast(LocalNotificationMethod.sessionChanged, session)
        return session
    }

    /// The canned answer of a side question.
    static let sideAnswer = "Short answer: SQLite keeps the session log in one file next to the project, needs no server, and its write-ahead log lets the daemon append events while clients read them. Nothing in the current task changes that."

    /// Files the demo's `files.search` knows, for every folder.
    static let demoFiles: [LocalFileHit] = [
        LocalFileHit(path: "docs/", kind: .dir), LocalFileHit(path: "src/", kind: .dir), LocalFileHit(path: "tests/", kind: .dir),
        LocalFileHit(path: "README.md", kind: .file), LocalFileHit(path: "package.json", kind: .file),
        LocalFileHit(path: "docs/payments.md", kind: .file),
        LocalFileHit(path: "src/lib/", kind: .dir), LocalFileHit(path: "src/routes/", kind: .dir),
        LocalFileHit(path: "src/lib/payments/", kind: .dir), LocalFileHit(path: "src/lib/components/", kind: .dir),
        LocalFileHit(path: "src/lib/payments/intent.ts", kind: .file), LocalFileHit(path: "src/lib/payments/parser.ts", kind: .file),
        LocalFileHit(path: "src/lib/components/PayButtons.svelte", kind: .file),
        LocalFileHit(path: "src/routes/checkout/", kind: .dir), LocalFileHit(path: "src/routes/checkout/+page.svelte", kind: .file),
        LocalFileHit(path: "tests/payments.test.ts", kind: .file),
    ]

    /// `files.search` over `demoFiles`: a folder's entries for an empty query or one ending in
    /// `/`, else the paths containing the query, file-name matches first.
    static func searchFiles(_ params: LocalFilesSearchParams) -> LocalFilesSearchResult {
        let query = params.query.lowercased()
        let limit = Int(min(params.limit ?? 50, 200))
        var hits: [LocalFileHit]
        if query.isEmpty || query.hasSuffix("/") {
            hits = demoFiles.filter { $0.parent == query }.sorted { ($0.isDirectory ? 0 : 1, $0.path) < ($1.isDirectory ? 0 : 1, $1.path) }
        } else {
            hits = demoFiles.filter { $0.path.lowercased().contains(query) }.sorted {
                let a = $0.name.lowercased().contains(query), b = $1.name.lowercased().contains(query)
                return a != b ? a : ($0.path.count, $0.path) < ($1.path.count, $1.path)
            }
        }
        return LocalFilesSearchResult(items: Array(hits.prefix(limit)), truncated: hits.count > limit)
    }

    /// Two custom commands: one of the project, one of the user.
    static let customCommands: [LocalCustomCommand] = [
        LocalCustomCommand(name: "review", description: "Review the uncommitted changes", argumentHint: "[path]", source: .project,
                           path: "/Users/avery/code/bloom-shop/.claude/commands/review.md"),
        LocalCustomCommand(name: "release:notes", description: "Draft release notes from the recent commits", source: .user,
                           path: "/Users/avery/.d1v/commands/release/notes.md"),
    ]

    static func expand(_ params: LocalCommandsExpandParams) -> String? {
        let arguments = params.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        switch params.name {
        case "review":
            return "Review the uncommitted changes in \(arguments.isEmpty ? "the repository" : arguments). List bugs first, then style issues, with file and line."
        case "release:notes":
            let body = "Draft release notes from the commits since the last tag, grouped by feature, fix and chore."
            return arguments.isEmpty ? body : body + "\n\n" + arguments
        default:
            return nil
        }
    }

    /// Answers `send` (and `more`, sent with it) in a turn. `taken` runs right after their
    /// `message` events, where the daemon announces that the inbox no longer holds them.
    private func runReply(to send: LocalSessionsSendParams, answer cannedAnswer: String? = nil,
                          more: [LocalSessionsSendParams] = [], taken: (() -> Void)? = nil) {
        let sessionId = send.sessionId
        if let session = sessions.first(where: { $0.id == sessionId }), session.titleSource != .user,
           !(events[sessionId] ?? []).contains(where: { if case .message = $0.body { return true }; return false }) {
            // The first message names the session: a heuristic title at once, the generated one later.
            let heuristic = String(send.text.prefix(40)) + (send.text.count > 40 ? "…" : "")
            let generation = nextTitleGeneration(sessionId)
            retitle(sessionId, generation: generation, after: 0, to: heuristic, emoji: nil)
            retitle(sessionId, generation: generation, after: titleDelay, to: Self.generatedTitle(from: send.text),
                    emoji: Self.generatedEmoji(from: send.text))
        }
        let running = sessions.first(where: { $0.id == sessionId })?.state == .running
        counter += 1
        let turnId = running ? currentTurn(sessionId) : "t\(counter)"
        let planning = sessions.first { $0.id == sessionId }?.plan == true
        let answer = cannedAnswer ?? (planning ? Self.plan : nil) ?? "On it. I read your note (“\(send.text.prefix(60))”) and checked the project: nothing else is blocking, so I'll keep the current plan and report back when the checks pass."
        // Attachments are echoed with their size, as the daemon does after copying them.
        let attachments = send.attachments.map { attachment -> LocalAttachment in
            var echoed = attachment
            echoed.size = (try? FileManager.default.attributesOfItem(atPath: attachment.path)[.size] as? NSNumber)?.uint64Value
            return echoed
        }
        let extras = LocalMessageExtras(attachments: attachments, mentions: send.mentions)
        var steps: [() -> Void] = [{
            self.emit(sessionId, .message(source: .user, text: send.text, extras: extras))
            for other in more {
                self.emit(sessionId, .message(source: .user, text: other.text,
                                              extras: LocalMessageExtras(attachments: other.attachments, mentions: other.mentions)))
            }
            taken?()
        }]
        if !running {
            steps.append { self.emit(sessionId, .turnStarted(turnId: turnId)); self.setState(sessionId, .running) }
        }
        steps += stream(sessionId, turnId: turnId, text: answer)
        steps.append { self.emit(sessionId, .assistantText(turnId: turnId, text: answer)) }
        steps.append {
            self.emit(sessionId, .turnFinished(turnId: turnId, outcome: .completed, wrapUp: planning ? nil : LocalWrapUp(
                recap: "Your message is handled and the dev server is still up. Nothing new needs your attention.",
                actions: ["Run the tests again"]), usage: LocalUsage(inputTokens: 12_400, outputTokens: 640, cachedTokens: 9_800)))
            self.setState(sessionId, .idle)
        }
        play(steps)
    }

    private static let plan = """
        The checkout already has a payment step, so this fits in without a new page.

        <proposed_plan>
        ## Let customers save a card

        **Goal:** a returning customer pays without typing the card again.

        1. **Data:** a `saved_cards` table with the provider's token and the last four digits.
        2. **Server:** `POST /api/cards` stores a token after a payment; `DELETE` removes it.
        3. **Checkout:** saved cards come first in `src/checkout.ts`, with "Use another card" below.

        **Checks:** the payment tests, and one new test for removing a card.

        **Assumption:** one default card per customer is enough for now.
        </proposed_plan>
        """

    /// A side question that asks to run a read-only shell command: read-only sessions ask before
    /// every shell command, so the pane has to show an approval card before it can answer.
    private func runSideApproval(sessionId: LocalSessionID, question: String) {
        let turnId = "t_side_\(sessionId)"
        let approval = LocalApproval(id: "ap_side_\(sessionId)", callId: "c_side_\(sessionId)", tool: "shell",
                                     summary: "Run: Check repository status", subject: "git status --short", grantPattern: "git status*")
        play([
            {
                self.emit(sessionId, .message(source: .user, text: question))
                self.emit(sessionId, .turnStarted(turnId: turnId))
                self.setState(sessionId, .running)
            },
            {
                self.emit(sessionId, .toolCall(turnId: turnId, callId: approval.callId, name: "shell",
                                               arguments: ["command": .string(approval.subject)]))
                self.emit(sessionId, .approvalRequested(turnId: turnId, approval: approval))
                self.setState(sessionId, .waiting)
            },
        ])
    }

    private func runSideApprovalResponse(_ answer: LocalApprovalsRespondParams) {
        let sessionId = answer.sessionId
        let turnId = currentTurn(sessionId)
        let allowed = answer.decision.allows
        let text = allowed ? Self.sideAnswer : "Understood, I did not run the command."
        var steps: [() -> Void] = [
            { self.emit(sessionId, .approvalResolved(approvalId: answer.approvalId, decision: answer.decision, by: .user)); self.setState(sessionId, .running) },
            {
                self.emit(sessionId, .toolResult(turnId: turnId, callId: "c_side_\(sessionId)", status: allowed ? .ok : .denied,
                                                 output: allowed ? " M src/checkout.ts" : "The user rejected this command.",
                                                 detail: nil))
            },
        ]
        steps += stream(sessionId, turnId: turnId, text: text)
        steps.append { self.emit(sessionId, .assistantText(turnId: turnId, text: text)) }
        steps.append {
            self.emit(sessionId, .turnFinished(turnId: turnId, outcome: .completed, wrapUp: LocalWrapUp(recap: "Side question answered."), usage: LocalUsage()))
            self.setState(sessionId, .idle)
        }
        play(steps)
    }

    private func runApproval(_ answer: LocalApprovalsRespondParams) {
        let sessionId = answer.sessionId
        if answer.approvalId.hasPrefix("ap_side_") {
            runSideApprovalResponse(answer)
            return
        }
        let turnId = currentTurn(sessionId)
        guard answer.approvalId == "ap_1", sessionId == Self.checkoutSession else {
            emit(sessionId, .approvalResolved(approvalId: answer.approvalId, decision: answer.decision, by: .user))
            return
        }
        let allowed = answer.decision.allows
        let diff = (events[sessionId] ?? []).lazy.compactMap { event -> String? in
            if case .approvalRequested(_, let approval) = event.body { return approval.diff }
            return nil
        }.first
        // A rejection with a note goes on with the note; one without it ends the turn.
        let text = allowed
            ? "The Apple Pay button is in place and only renders when `paymentRequest` is available. The payment tests still pass."
            : answer.feedback.map { "Understood, I left `PayButtons.svelte` unchanged and will go with your note instead: “\($0)”" }
                ?? "Understood, I left `PayButtons.svelte` unchanged. Apple Pay needs that button, so tell me where you would rather put it."
        var steps: [() -> Void] = [
            { self.emit(sessionId, .approvalResolved(approvalId: answer.approvalId, decision: answer.decision, by: .user)); self.setState(sessionId, .running) },
            {
                self.emit(sessionId, .toolResult(turnId: turnId, callId: "c5", status: allowed ? .ok : .denied,
                                                 output: allowed ? "Edited src/lib/components/PayButtons.svelte" : "The user rejected this edit.",
                                                 detail: allowed ? ["path": "src/lib/components/PayButtons.svelte", "diff": .string(diff ?? "")] : nil))
            },
        ]
        if allowed {
            steps.append {
                self.emit(sessionId, .todo(turnId: turnId, items: [
                    LocalTodoItem(content: "Read the checkout flow", status: .completed),
                    LocalTodoItem(content: "Add the Apple Pay button", status: .completed),
                    LocalTodoItem(content: "Create the payment request on the server", status: .completed),
                    LocalTodoItem(content: "Run the payment tests", status: .inProgress),
                ]))
            }
            steps.append { self.emit(sessionId, .taskNote(taskId: "task_vitest", text: "Payment tests re-ran: 10 passed.")) }
        }
        steps += stream(sessionId, turnId: turnId, text: text)
        steps.append { self.emit(sessionId, .assistantText(turnId: turnId, text: text)) }
        if allowed {
            steps.append {
                self.emit(sessionId, .todo(turnId: turnId, items: [
                    LocalTodoItem(content: "Read the checkout flow", status: .completed),
                    LocalTodoItem(content: "Add the Apple Pay button", status: .completed),
                    LocalTodoItem(content: "Create the payment request on the server", status: .completed),
                    LocalTodoItem(content: "Run the payment tests", status: .completed),
                ]))
            }
        }
        steps.append {
            self.emit(sessionId, .turnFinished(turnId: turnId, outcome: .completed, wrapUp: LocalWrapUp(
                recap: allowed
                    ? "Apple Pay shows on the checkout page in Safari, and the 10 payment tests pass. The domain association file is not added yet, so Apple Pay will not work in production."
                    : "Nothing changed. Apple Pay still needs a button on the checkout page.",
                ask: allowed ? "Add the domain association file now?" : nil,
                actions: allowed ? ["Add the file", "Not now"] : []),
                usage: LocalUsage(inputTokens: 96_000, outputTokens: 5_400, cachedTokens: 71_000)))
            self.setState(sessionId, .idle)
            self.finish("task_explore", state: .succeeded, exitCode: 0)
        }
        play(steps)
    }

    private func finish(_ taskId: LocalTaskID, state: LocalTaskState, exitCode: Int32?) {
        guard let index = tasks.firstIndex(where: { $0.id == taskId }), !tasks[index].state.isTerminal else { return }
        tasks[index].state = state
        tasks[index].exitCode = exitCode
        tasks[index].endedAt = Self.now()
        tasks[index].cpu = 0
        tasks[index].rss = 0
        tasks[index].ports = []
        outputs[taskId, default: ""] += state == .stopped ? "\n^C stopped\n" : "\ndone\n"
        let task = tasks[index]
        broadcast(LocalNotificationMethod.taskChanged, task)
        let note = state == .stopped ? "“\(task.title)” was stopped." : "“\(task.title)” finished."
        switch task.wake {
        case .origin: emit(task.origin.sessionId, .taskNote(taskId: taskId, text: note))
        case .session(let sessionId): emit(sessionId, .taskNote(taskId: taskId, text: note))
        case .none, .unknown: break
        }
    }

    // MARK: - Resource ticks

    private func startTicking() {
        guard timer == nil, let tickInterval else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + tickInterval, repeating: tickInterval)
        timer.setEventHandler { [weak self] in self?.tickOnce() }
        timer.resume()
        self.timer = timer
    }

    /// Moves CPU and memory a little and appends output, for every running task.
    func tickOnce() {
        guard !connections.isEmpty else { return }
        tick += 1
        for index in tasks.indices where tasks[index].state == .running {
            let wave = Float((tick * 7 + index * 13) % 10) / 10
            switch tasks[index].kind {
            case .devServer:
                tasks[index].cpu = 2 + wave * 9
                tasks[index].rss = tasks[index].rss &+ UInt64((tick % 3) * 400_000)
                if tick % 3 == 0 { outputs[tasks[index].id, default: ""] += "  GET /checkout 200 in \(12 + tick % 40)ms\n" }
            case .shell:
                tasks[index].cpu = tick % 5 == 0 ? 38 + wave * 40 : wave * 2
                if tick % 5 == 0 { outputs[tasks[index].id, default: ""] += " ✓ src/lib/payments/intent.test.ts (6 tests) \(30 + tick % 20)ms\n" }
            case .subagent:
                if tick % 4 == 0 { outputs[tasks[index].id, default: ""] += "Reading src/lib/payments/file\(tick).ts\n" }
            default:
                tasks[index].cpu = wave * 3
            }
            broadcast(LocalNotificationMethod.taskChanged, tasks[index])
        }
    }
}

extension LocalEvent {
    /// An event without its session and seq, for writing fixtures in order.
    struct Draft {
        var at: LocalMillis
        var agentPath: [String] = ["main"]
        var body: LocalEventBody
    }

    /// Numbers drafts from seq 1.
    static func number(_ drafts: inout [Draft], sessionId: LocalSessionID) -> [LocalEvent] {
        drafts.enumerated().map { LocalEvent(sessionId: sessionId, seq: UInt64($0.offset + 1), at: $0.element.at, agentPath: $0.element.agentPath, body: $0.element.body) }
    }
}
/// Usage of the local agents in demo mode: two limits, one limit, credits, and a missing plan.
private struct DemoAgentUsage: Encodable {
    struct Window: Encodable {
        let label: String
        let used: Double
        var left: Double?
        var total: Double?
        var group: String?
    }
    let id, name: String
    var status = "ok"
    var account = "default"
    var accounts = ["default"]
    var windows: [Window] = []
    struct Week: Encodable { let tokens, cost: Double }
    var connected: [String]?
    var week: Week?

    /// `-demoNoAgents YES`: a Mac without any agent.
    static var all: [DemoAgentUsage] {
        guard UserDefaults.standard.string(forKey: "demoNoAgents") != nil else { return installed }
        // `-demoNoAgents unavailable`: agents whose usage cannot be read.
        let status = UserDefaults.standard.string(forKey: "demoNoAgents") ?? ""
        return installed.map { DemoAgentUsage(id: $0.id, name: $0.name, status: status == "YES" ? "not_installed" : status) }
    }

    private static let installed = [
        DemoAgentUsage(id: "codex", name: "Codex · ChatGPT", windows: [Window(label: "5h", used: 0), Window(label: "7d", used: 79)]),
        DemoAgentUsage(id: "claude", name: "Claude Code", windows: [Window(label: "5h", used: 81), Window(label: "7d", used: 89)]),
        DemoAgentUsage(id: "copilot", name: "GitHub Copilot", windows: [Window(label: "AI", used: 1)]),
        DemoAgentUsage(id: "opencode", name: "OpenCode", status: "signed_in", connected: ["groq", "opencode"], week: Week(tokens: 29_399_723, cost: 0.42)),
        DemoAgentUsage(id: "codebuddy", name: "CodeBuddy · WorkBuddy", windows: [Window(label: "credits", used: 0.14, left: 2097.01, total: 2100)]),
        DemoAgentUsage(id: "antigravity", name: "Google Antigravity", windows: [
            Window(label: "5h", used: 12, group: "Gemini"), Window(label: "7d", used: 38, group: "Gemini"),
            Window(label: "5h", used: 0, group: "Claude and GPT"), Window(label: "7d", used: 64, group: "Claude and GPT"),
        ]),
        DemoAgentUsage(id: "dsh", name: "DeepSeek Harness", status: "signed_in"),
        DemoAgentUsage(id: "mcode", name: "MiniMax Code", status: "not_installed"),
        DemoAgentUsage(id: "zcode", name: "ZCode", status: "signed_in"),
    ]
}
#endif
