#if os(macOS)
import Foundation
import Observation

/// Whether the local workbench is offered in this build: the direct (dmg) macOS build only,
/// because the daemon runs outside the App Store sandbox.
public enum LocalWorkbench {
    public static var isAvailable: Bool { AppDistribution.isDirect }
}

/// State of the local workbench and background-tasks page, fed by a `LocalClient`.
///
/// Holds the session list, one transcript per opened session and the global task board.
/// The reducers it calls (`LocalTranscript`, `LocalSessionDirectory`, `LocalTaskBoard`) are pure;
/// this type only routes notifications to them and wraps the client's calls for the views.
@MainActor
@Observable
public final class LocalAgentStore {
    public private(set) var connection: LocalConnectionState = .idle
    public private(set) var directory = LocalSessionDirectory()
    public private(set) var transcripts: [LocalSessionID: LocalTranscript] = [:]
    public private(set) var board = LocalTaskBoard()
    /// Session shown in the workbench.
    public var selectedSessionId: LocalSessionID? {
        didSet {
            if let selectedSessionId, selectedSessionId != oldValue { open(selectedSessionId) }
        }
    }
    /// Task selected on the background-tasks page.
    public var selectedTaskId: LocalTaskID?
    /// Last failed action, shown as a banner until dismissed.
    public var lastError: String?

    @ObservationIgnored private let client: LocalClient
    @ObservationIgnored private let launchPolicy: LaunchPolicy?
    @ObservationIgnored private var consumer: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var subscribedGlobally = false
    @ObservationIgnored private var openedSessions: Set<LocalSessionID> = []
    @ObservationIgnored private var backfilling: Set<LocalSessionID> = []

    /// A store over any client; `launchPolicy` decides whether connecting may start the daemon.
    init(client: LocalClient, launchPolicy: LaunchPolicy? = nil) {
        self.client = client
        self.launchPolicy = launchPolicy
    }

    /// The store for this Mac's daemon socket.
    public static func live(socketPath: String = LocalDaemonPaths.socket().path) -> LocalAgentStore {
        let policy = LaunchPolicy()
        let launcher = LocalDaemonLauncher(socketPath: socketPath)
        let client = LocalClient(connector: {
            if policy.mayLaunch { try await launcher.ensureRunning() }
            return try await UnixSocketTransport.connect(path: socketPath)
        })
        return LocalAgentStore(client: client, launchPolicy: policy)
    }

    /// A store over a scripted transport (demo mode and tests).
    public static func scripted(connector: @escaping LocalClient.Connector) -> LocalAgentStore {
        LocalAgentStore(client: LocalClient(connector: connector, backoff: LocalBackoff(base: .milliseconds(50), maximum: .seconds(1))))
    }

    // MARK: Derived

    public var sessions: [LocalSessionInfo] { directory.sorted }
    public var tasks: [LocalTaskInfo] { board.all }
    public var activeTaskCount: Int { board.activeCount }
    public var selectedSession: LocalSessionInfo? { selectedSessionId.flatMap { directory[$0] } }
    /// Active background tasks per session (the count on a sidebar row).
    public var activeTaskCountBySession: [LocalSessionID: Int] { board.activeCountBySession }

    /// Folder a new session starts in without asking: the selected session's, else the most
    /// recently active one's. Nil when there is no session yet.
    public var defaultFolder: URL? {
        (selectedSession ?? sessions.first).map { URL(fileURLWithPath: $0.folder, isDirectory: true) }
    }

    public func session(_ id: LocalSessionID) -> LocalSessionInfo? { directory[id] }

    public func transcript(for sessionId: LocalSessionID) -> LocalTranscript {
        transcripts[sessionId] ?? LocalTranscript(sessionId: sessionId)
    }

    // MARK: Connection

    /// Connects (once). With `launchDaemon`, a daemon that is not running is started; without
    /// it, the store only attaches to one that is already up (used for the sidebar badge).
    public func connect(launchDaemon: Bool) {
        let newlyAllowed = launchDaemon && launchPolicy?.mayLaunch == false
        if launchDaemon { launchPolicy?.mayLaunch = true }
        if !started {
            started = true
            consumer = Task { [weak self, client] in
                for await notification in client.notifications {
                    self?.apply(notification)
                }
            }
            Task { await client.start() }
        } else if newlyAllowed, !connection.isConnected {
            // Retry now instead of after the backoff, this time starting the daemon.
            Task { [client] in
                await client.stop()
                await client.start()
            }
        }
    }

    /// Closes the connection (sign-out).
    public func disconnect() {
        Task { [client] in await client.stop() }
    }

    /// Routes one notification to the reducers. Internal so tests can drive it directly.
    func apply(_ notification: LocalNotification) {
        switch notification {
        case .event(let event):
            var transcript = transcript(for: event.sessionId)
            transcript.apply(event)
            transcripts[event.sessionId] = transcript
            if transcript.hasGap, openedSessions.contains(event.sessionId) { backfill(event.sessionId) }
        case .streamDelta(let delta):
            var transcript = transcript(for: delta.sessionId)
            transcript.apply(delta)
            transcripts[delta.sessionId] = transcript
        case .sessionChanged(let session):
            directory.upsert(session)
        case .taskChanged(let task):
            board.upsert(task)
        case .connection(let state):
            connection = state
            if state.isConnected { Task { await reload() } }
        case .unknown:
            break
        }
    }

    /// Reads the lists again and the live text of opened sessions (deltas are not replayed).
    func reload() async {
        do {
            if !subscribedGlobally {
                subscribedGlobally = true
                try await client.subscribe()
            }
            directory.replaceAll(try await client.listSessions())
            board.replaceAll(try await client.listTasks(LocalTasksListParams(includeFinished: true)))
            if selectedSessionId == nil { selectedSessionId = sessions.first?.id }
            for sessionId in openedSessions {
                await refreshLiveText(sessionId)
            }
        } catch {
            report(error)
        }
    }

    /// Subscribes to a session's events (replaying what this client has not seen) once. Used by
    /// windows that show a session other than the selected one.
    public func open(_ sessionId: LocalSessionID) {
        guard !openedSessions.contains(sessionId) else { return }
        openedSessions.insert(sessionId)
        let afterSeq = transcript(for: sessionId).lastSeq
        Task {
            do {
                try await client.subscribe(sessionId: sessionId, afterSeq: afterSeq)
                await refreshLiveText(sessionId)
            } catch {
                // Remembered by the client and re-sent once the connection is back.
            }
        }
    }

    private func refreshLiveText(_ sessionId: LocalSessionID) async {
        guard let result = try? await client.getSession(sessionId) else { return }
        directory.upsert(result.session)
        var transcript = transcript(for: sessionId)
        transcript.setLiveSnapshot(result.liveText)
        transcripts[sessionId] = transcript
    }

    /// Fills a gap in a transcript with `events.list`.
    private func backfill(_ sessionId: LocalSessionID) {
        guard !backfilling.contains(sessionId) else { return }
        backfilling.insert(sessionId)
        Task {
            defer { backfilling.remove(sessionId) }
            try? await Task.sleep(for: .milliseconds(300))
            var more = true
            while more, transcript(for: sessionId).hasGap {
                guard let page = try? await client.listEvents(LocalEventsListParams(sessionId: sessionId, afterSeq: transcript(for: sessionId).lastSeq)) else { return }
                var transcript = transcript(for: sessionId)
                transcript.apply(page.events)
                transcripts[sessionId] = transcript
                more = page.hasMore && !page.events.isEmpty
            }
        }
    }

    private func report(_ error: Error) {
        if case LocalClientError.notConnected = error { return }
        if case LocalClientError.disconnected = error { return }
        lastError = LocalAgentStore.message(for: error)
    }

    /// A sentence for a failed call.
    nonisolated static func message(for error: Error) -> String {
        switch error {
        case LocalClientError.rpc(let rpc): return rpc.message
        case LocalClientError.timedOut: return String(localized: "The local agent did not answer in time.")
        case LocalClientError.notConnected, LocalClientError.disconnected: return String(localized: "The local agent is not connected.")
        default: return error.localizedDescription
        }
    }

    private func perform(_ action: @escaping @Sendable (LocalClient) async throws -> Void) {
        Task { [client] in
            do {
                try await action(client)
            } catch {
                await MainActor.run { self.report(error) }
            }
        }
    }

    // MARK: Session actions

    /// Starts a session in `folder` and selects it. No title is sent, so the daemon names the
    /// session (a placeholder, then a generated title) and keeps it up to date.
    public func createSession(in folder: URL) async {
        do {
            let session = try await client.createSession(LocalSessionsCreateParams(cwd: folder.path))
            directory.upsert(session)
            selectedSessionId = session.id
        } catch {
            report(error)
        }
    }

    /// Sends a message; while a turn runs, `delivery` decides whether it steers it or waits.
    public func send(_ text: String, to sessionId: LocalSessionID, delivery: LocalDelivery = .queue) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        perform { try await $0.send(LocalSessionsSendParams(sessionId: sessionId, text: trimmed, delivery: delivery)) }
    }

    public func interrupt(_ sessionId: LocalSessionID) {
        perform { try await $0.interrupt(sessionId) }
    }

    public func archive(_ sessionId: LocalSessionID) {
        perform { try await $0.archive(sessionId) }
    }

    /// Renames a session. The new title shows at once and becomes the user's, so the daemon
    /// stops regenerating it. An empty title is ignored.
    public func rename(_ sessionId: LocalSessionID, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, directory[sessionId]?.title != trimmed else { return }
        update(sessionId, LocalSessionsUpdateParams(sessionId: sessionId, title: trimmed)) {
            $0.title = trimmed
            $0.titleSource = .user
        }
    }

    /// Changes the emoji shown before a session's title.
    public func setEmoji(_ emoji: String, for sessionId: LocalSessionID) {
        let trimmed = emoji.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, directory[sessionId]?.emoji != trimmed else { return }
        update(sessionId, LocalSessionsUpdateParams(sessionId: sessionId, emoji: trimmed)) { $0.emoji = trimmed }
    }

    /// Applies `change` locally, then sends `params`. On failure the change is undone, unless
    /// the daemon has sent a newer copy meanwhile.
    private func update(_ sessionId: LocalSessionID, _ params: LocalSessionsUpdateParams, change: (inout LocalSessionInfo) -> Void) {
        guard let before = directory.patch(sessionId, change) else { return }
        let optimistic = directory[sessionId]
        Task { [client] in
            do {
                try await client.updateSession(params)
            } catch {
                if directory[sessionId] == optimistic { directory.patch(sessionId) { $0 = before } }
                report(error)
            }
        }
    }

    public func respond(to approval: LocalApproval, in sessionId: LocalSessionID, with decision: LocalDecision) {
        perform { try await $0.respond(LocalApprovalsRespondParams(sessionId: sessionId, approvalId: approval.id, decision: decision)) }
    }

    // MARK: Task actions

    public func stopTask(_ taskId: LocalTaskID) {
        perform { try await $0.stopTask(taskId) }
    }

    public func restartTask(_ taskId: LocalTaskID) {
        perform { try await $0.restartTask(taskId) }
    }

    /// Pins a task so it outlives its session, or unpins it.
    public func setPinned(_ pinned: Bool, taskId: LocalTaskID) {
        perform { try await $0.pinTask(taskId, pinned: pinned) }
    }

    public func stopAllTasks(of sessionId: LocalSessionID) {
        perform { try await $0.stopSessionTasks(sessionId) }
    }

    /// Reads a task's output from `offset` (nil: the last `maxBytes`).
    public func tail(_ taskId: LocalTaskID, offset: UInt64?) async -> LocalTasksTailResult? {
        try? await client.tail(LocalTasksTailParams(taskId: taskId, offset: offset))
    }
}

/// Whether the connector may start the daemon. Shared with the connector closure.
final class LaunchPolicy: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var mayLaunch: Bool {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}
#endif
