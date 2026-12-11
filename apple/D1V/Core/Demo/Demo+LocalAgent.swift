#if DEBUG && os(macOS)
import Foundation

/// A scripted stand-in for the local daemon `d1vd`, for demo mode and tests.
///
/// Speaks the real wire protocol over `ScriptedLocalTransport`: answers every client → daemon
/// method, replays events on `events.subscribe`, and pushes notifications. The scenario has two
/// sessions (one with an `explore#2` subagent and a pending approval, one finished with a recap),
/// six tasks of mixed kinds and states whose CPU, memory and output tick every two seconds, and a
/// scripted agent that answers messages and approvals with streamed text.
public final class DemoLocalDaemon: @unchecked Sendable {
    public static let shared = DemoLocalDaemon()

    private let queue = DispatchQueue(label: "ai.d1v.demo.local-daemon")
    private var sessions: [LocalSessionInfo] = []
    private var events: [LocalSessionID: [LocalEvent]] = [:]
    private var tasks: [LocalTaskInfo] = []
    private var outputs: [LocalTaskID: String] = [:]
    private var connections: [ScriptedLocalTransport] = []
    private var timer: DispatchSourceTimer?
    private var tick = 0
    private var counter = 100
    private let stepDelay: TimeInterval
    private let tickInterval: TimeInterval?

    /// `stepDelay` paces the scripted agent; `tickInterval` nil turns resource ticks off (tests).
    public init(stepDelay: TimeInterval = 0.35, tickInterval: TimeInterval? = 2) {
        self.stepDelay = stepDelay
        self.tickInterval = tickInterval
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
            startTicking()
        }
        return transport
    }

    /// Drops every connection, like a daemon restart; clients reconnect.
    public func dropConnections() {
        let dropped = queue.sync { () -> [ScriptedLocalTransport] in
            defer { connections.removeAll() }
            return connections
        }
        dropped.forEach { $0.disconnect() }
    }

    static func now() -> LocalMillis { LocalMillis(Date().timeIntervalSince1970 * 1000) }

    // MARK: - Scenario

    static let checkoutSession = "ses_checkout"
    static let docsSession = "ses_docs"

    private func seed(now: LocalMillis) {
        let minute: LocalMillis = 60_000
        sessions = [
            LocalSessionInfo(id: Self.checkoutSession, title: "Apple Pay in checkout", cwd: "/Users/avery/code/bloom-shop", state: .waiting,
                             preset: .ask, model: "d1v-coder", color: 6, lastSeq: 0, createdAt: now - 42 * minute, updatedAt: now - 1 * minute),
            LocalSessionInfo(id: Self.docsSession, title: "Fix docs links", cwd: "/Users/avery/code/bloom-docs", state: .idle,
                             preset: .acceptEdits, model: "d1v-coder", color: 1, lastSeq: 0, createdAt: now - 180 * minute, updatedAt: now - 25 * minute),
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
            .init(at: now - 38 * minute, body: .toolCall(turnId: "t1", callId: "c2", name: "start_task", arguments: ["kind": "dev_server", "command": "pnpm dev"])),
            .init(at: now - 38 * minute, body: .toolResult(turnId: "t1", callId: "c2", status: .ok, output: "Started task_dev_shop on :3000", detail: ["task_id": "task_dev_shop"])),
            .init(at: now - 37 * minute, body: .toolCall(turnId: "t1", callId: "c3", name: "spawn_agent", arguments: ["agent": "explore", "brief": "Map every code path that creates a payment intent."])),
            .init(at: now - 37 * minute, body: .toolResult(turnId: "t1", callId: "c3", status: .ok, output: "explore#2 started", detail: ["task_id": "task_explore"])),
            .init(at: now - 36 * minute, agentPath: explore, body: .toolCall(turnId: "t1", callId: "c4", name: "run", arguments: ["command": "pnpm vitest --watch src/lib/payments"])),
            .init(at: now - 36 * minute, agentPath: explore, body: .toolResult(turnId: "t1", callId: "c4", status: .ok, output: "Started task_vitest", detail: ["task_id": "task_vitest"])),
            .init(at: now - 30 * minute, agentPath: explore, body: .assistantText(turnId: "t1", text: "Found three places that create a payment intent:\n\n1. `src/routes/checkout/+page.server.ts` (card)\n2. `src/routes/api/intent/+server.ts` (used by the mobile web flow)\n3. `src/lib/payments/subscription.ts` (gift subscriptions)\n\nOnly the first one is on the checkout page.")),
            .init(at: now - 12 * minute, body: .taskNote(taskId: "task_build", text: "`pnpm build` succeeded in 41s.")),
            .init(at: now - 3 * minute, body: .todo(turnId: "t1", items: [
                LocalTodoItem(content: "Read the checkout flow", status: .completed),
                LocalTodoItem(content: "Add the Apple Pay button", status: .inProgress),
                LocalTodoItem(content: "Create the payment request on the server", status: .pending),
                LocalTodoItem(content: "Run the payment tests", status: .pending),
            ])),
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
        func reply<R: Encodable>(_ result: R) -> [String] { (try? LocalFrameEncoder.response(id: id, result: result)).map { [$0] } ?? [] }
        func fail(_ code: LocalErrorCode, _ message: String) -> [String] {
            (try? LocalFrameEncoder.errorResponse(id: id, error: LocalRPCError(code: code, message: message))).map { [$0] } ?? []
        }
        func params<P: Decodable>(_ type: P.Type) -> P? { try? LocalParams<P>.decode(data) }
        let now = Self.now()

        switch method {
        case LocalMethod.hello:
            return reply(LocalHelloResult(protocol: LocalProtocol.version, daemonVersion: "0.1.0-demo", pid: 4242))
        case LocalMethod.sessionsList:
            let includeArchived = params(LocalSessionsListParams.self)?.includeArchived ?? false
            return reply(LocalSessionsListResult(sessions: sessions.filter { includeArchived || $0.state != .archived }))
        case LocalMethod.sessionsGet:
            guard let ref = params(LocalSessionRef.self), let session = sessions.first(where: { $0.id == ref.sessionId }) else { return fail(.notFound, "no such session") }
            return reply(LocalSessionsGetResult(session: session, liveText: ""))
        case LocalMethod.sessionsCreate:
            guard let create = params(LocalSessionsCreateParams.self) else { return fail(.invalidParams, "cwd is required") }
            counter += 1
            let session = LocalSessionInfo(id: "ses_\(counter)", title: create.title ?? (create.cwd as NSString).lastPathComponent, cwd: create.cwd,
                                           state: .idle, preset: create.preset, engine: create.engine, model: create.model ?? "d1v-coder",
                                           color: UInt8((sessions.count * 5) % 12), lastSeq: 0, createdAt: now, updatedAt: now)
            sessions.append(session)
            events[session.id] = []
            broadcast(LocalNotificationMethod.sessionChanged, session)
            return reply(session)
        case LocalMethod.sessionsSend:
            guard let send = params(LocalSessionsSendParams.self), sessions.contains(where: { $0.id == send.sessionId }) else { return fail(.notFound, "no such session") }
            queue.async { self.runReply(to: send) }
            return reply(LocalEmpty())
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
            return reply(LocalEmpty())
        case LocalMethod.sessionsUpdate:
            guard let update = params(LocalSessionsUpdateParams.self), let index = sessions.firstIndex(where: { $0.id == update.sessionId }) else { return fail(.notFound, "no such session") }
            if let title = update.title { sessions[index].title = title }
            if let preset = update.preset { sessions[index].preset = preset }
            if let model = update.model { sessions[index].model = model }
            sessions[index].updatedAt = now
            broadcast(LocalNotificationMethod.sessionChanged, sessions[index])
            return reply(LocalEmpty())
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
        default:
            return fail(.methodNotFound, method)
        }
    }

    // MARK: - Scripted agent (runs on `queue`)

    private func broadcast<P: Encodable>(_ method: String, _ params: P) {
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

    private func runReply(to send: LocalSessionsSendParams) {
        let sessionId = send.sessionId
        let running = sessions.first(where: { $0.id == sessionId })?.state == .running
        counter += 1
        let turnId = running ? currentTurn(sessionId) : "t\(counter)"
        let answer = "On it. I read your note (“\(send.text.prefix(60))”) and checked the project: nothing else is blocking, so I'll keep the current plan and report back when the checks pass."
        var steps: [() -> Void] = [{ self.emit(sessionId, .message(source: .user, text: send.text)) }]
        if !running {
            steps.append { self.emit(sessionId, .turnStarted(turnId: turnId)); self.setState(sessionId, .running) }
        }
        steps += stream(sessionId, turnId: turnId, text: answer)
        steps.append { self.emit(sessionId, .assistantText(turnId: turnId, text: answer)) }
        steps.append {
            self.emit(sessionId, .turnFinished(turnId: turnId, outcome: .completed, wrapUp: LocalWrapUp(
                recap: "Your message is handled and the dev server is still up. Nothing new needs your attention.",
                actions: ["Run the tests again"]), usage: LocalUsage(inputTokens: 12_400, outputTokens: 640, cachedTokens: 9_800)))
            self.setState(sessionId, .idle)
        }
        play(steps)
    }

    private func runApproval(_ answer: LocalApprovalsRespondParams) {
        let sessionId = answer.sessionId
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
        let text = allowed
            ? "The Apple Pay button is in place and only renders when `paymentRequest` is available. The payment tests still pass."
            : "Understood, I left `PayButtons.svelte` unchanged. Apple Pay needs that button, so tell me where you would rather put it."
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
#endif
