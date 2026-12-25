#if canImport(AppKit)
import AppKit
#endif
import Foundation
import Observation

/// Whether the local workbench is offered in this build: the direct (dmg) macOS build only,
/// because the daemon runs outside the App Store sandbox.
public enum LocalWorkbench {
    public static var isAvailable: Bool { AppDistribution.isDirect }
}

/// One session's transcript, observed on its own: a delta or event in one session invalidates
/// only the views of that session. Approvals and the recap are copied out and only change when
/// they do, so the system integrations are not invalidated by streaming text.
@MainActor
@Observable
public final class LocalTranscriptState {
    /// Bumped when events change the transcript; readers of `items` observe only this.
    private var eventsVersion = 0
    /// Bumped when live text changes.
    private var liveVersion = 0
    /// Mutated in place; observed through the two versions above.
    @ObservationIgnored private var storage: LocalTranscript
    public private(set) var pendingApprovals: [LocalApprovalEntry] = []
    public private(set) var latestWrapUp: LocalWrapUp?
    /// The main agent's turn in progress, observed apart from the live text.
    public private(set) var runningTurnId: LocalTurnID?
    /// What the main agent streams right now. Changes when that does, not with every delta.
    public private(set) var livePhase = LivePhase.waiting

    public enum LivePhase: Sendable { case waiting, thinking, writing }

    init(sessionId: LocalSessionID) {
        storage = LocalTranscript(sessionId: sessionId)
    }

    /// A successful snapshot can be empty. A transport failure cannot stand in for one.
    public private(set) var isLoaded = false
    var loadError: String?
    var earlierError: String?

    func install(_ page: LocalEventsListResult) {
        if let first = page.events.first {
            begin(from: first.seq, hasEarlier: page.hasMore && first.seq > 1)
            apply(page.events)
        }
        markLoaded()
    }

    func markLoaded() {
        loadError = nil
        isLoaded = true
    }

    /// Older events exist than those loaded.
    public var hasEarlier: Bool {
        _ = eventsVersion
        return storage.hasEarlier
    }

    /// Where a tail page began (see `LocalTranscript.begin`).
    func begin(from fromSeq: UInt64, hasEarlier: Bool) {
        storage.begin(from: fromSeq, hasEarlier: hasEarlier)
        eventsVersion &+= 1
    }

    func endEarlier() {
        storage.endEarlier()
        eventsVersion &+= 1
    }

    /// Puts an earlier page of the log (oldest first, ending just before what is loaded) in front.
    func prepend(_ page: [LocalEvent], hasEarlier: Bool) {
        guard let rebuilt = storage.prepending(page, hasEarlier: hasEarlier) else { return }
        storage = rebuilt
        eventsVersion &+= 1
        liveVersion &+= 1
        refreshDerived()
    }

    /// The whole transcript; changes with every event and every delta.
    public var transcript: LocalTranscript {
        _ = eventsVersion
        _ = liveVersion
        return storage
    }

    /// The rows only: not invalidated while live text streams in.
    public var items: [LocalTranscriptItem] {
        _ = eventsVersion
        return storage.items
    }

    /// The rows as shown, with quiet steps grouped: not invalidated while live text streams in.
    public var segments: [LocalTranscriptSegment] {
        _ = eventsVersion
        return storage.segments
    }

    /// File edits, newest first: not invalidated while live text streams in.
    public var changes: [LocalFileChange] {
        _ = eventsVersion
        return storage.changes
    }

    /// Applies events in place (no copy of the rows) and refreshes the derived values.
    func apply(_ events: some Sequence<LocalEvent>) {
        let before = storage.lastSeq
        for event in events { storage.apply(event) }
        guard storage.lastSeq != before else { return }
        // An event can also end live text (the step it streamed is complete).
        eventsVersion &+= 1
        liveVersion &+= 1
        refreshDerived()
    }

    func apply(_ delta: LocalStreamDelta) {
        guard delta.sessionId == storage.sessionId, !delta.text.isEmpty else { return }
        storage.apply(delta)
        liveVersion &+= 1
        // The first delta of a turn can start it before `turn.started` arrives.
        if storage.runningTurnId != runningTurnId { runningTurnId = storage.runningTurnId }
        refreshPhase()
    }

    /// The thought streaming under `key`, or the main agent's. Not observed: the views that show
    /// it look at their own pace instead of drawing every delta.
    func liveThought(_ key: LocalLiveStream.Key? = nil) -> String? {
        storage.live.last { stream in
            if let key { return stream.key == key }
            return stream.key.channel == .reasoning && stream.key.agentPath.count <= 1
        }?.text
    }

    private func refreshPhase() {
        var phase = LivePhase.waiting
        for stream in storage.live where stream.key.agentPath.count <= 1 {
            if stream.key.channel == .text { phase = .writing; break }
            if stream.key.channel == .reasoning { phase = .thinking }
        }
        if phase != livePhase { livePhase = phase }
    }

    /// See `LocalTranscript.closeApproval`.
    func closeApproval(_ approvalId: String) {
        guard storage.closeApproval(approvalId) else { return }
        eventsVersion &+= 1
        refreshDerived()
    }

    func setLiveSnapshot(_ text: String) {
        storage.setLiveSnapshot(text)
        liveVersion &+= 1
        refreshPhase()
    }

    private func refreshDerived() {
        refreshPhase()
        let approvals = storage.pendingApprovals
        if approvals != pendingApprovals { pendingApprovals = approvals }
        let wrapUp = storage.latestWrapUp
        if wrapUp != latestWrapUp { latestWrapUp = wrapUp }
        if storage.runningTurnId != runningTurnId { runningTurnId = storage.runningTurnId }
    }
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
    /// The sessions have been listed at least once, so an empty list really is empty.
    public private(set) var hasListed = false
    public internal(set) var directory = LocalSessionDirectory() {
        didSet { sessionsDirty = true }
    }
    /// One state per session seen; the dictionary only changes when a session is added.
    public private(set) var transcriptStates: [LocalSessionID: LocalTranscriptState] = [:]
    public private(set) var board = LocalTaskBoard() {
        didSet { boardDirty = true }
    }
    /// Visible sessions, most recently updated first. Stored, so reading it does not sort.
    public private(set) var sessions: [LocalSessionInfo] = []
    /// Queued, running and waiting tasks: the sidebar badge. Only changes when the count does,
    /// so CPU and memory ticks of tasks do not invalidate the sidebar.
    public private(set) var activeTaskCount = 0
    /// Active background tasks per session (the count on a sidebar row); changes only when a count does.
    public private(set) var activeTaskCountBySession: [LocalSessionID: Int] = [:]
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
    #if os(macOS)
    /// Why the daemon could not be started on the last attempt, while not connected.
    public internal(set) var launchProblem: LocalDaemonLauncher.LaunchError?
    #endif
    /// Per session, the user's messages the session has not taken yet, as shown under the
    /// transcript, oldest first. Empty sessions have no key.
    public private(set) var pendingMessages: [LocalSessionID: [LocalInboxEntry]] = [:]

    @ObservationIgnored let client: LocalClient
    #if os(macOS)
    /// Browsers connected through the D1V extension; read by the connect card and Settings.
    @ObservationIgnored private(set) lazy var browser = LocalBrowserConnection(client: client)
    #endif
    @ObservationIgnored private(set) lazy var schedules = LocalSchedules(client: client)
    #if os(macOS)
    /// Cloud Computer: this Mac used from phones and tablets.
    @ObservationIgnored private(set) lazy var remote = LocalRemoteControl(client: client)
    #endif
    /// Called each time the daemon (re)connects, after the lists are being reloaded.
    @ObservationIgnored var initialSessionFilter: ((LocalSessionInfo) -> Bool)?
    @ObservationIgnored var onConnected: (@MainActor () -> Void)?
    /// A remote computer changed what this device may do.
    @ObservationIgnored var onRemoteAccess: (@MainActor (RemoteSelfInfo) -> Void)?
    @ObservationIgnored private var lifecycle: Task<Void, Never>?
    #if os(macOS)
    @ObservationIgnored private let launchPolicy: LaunchPolicy?
    #endif
    @ObservationIgnored private var consumer: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var subscribedGlobally = false
    @ObservationIgnored private var openingSessions: Set<LocalSessionID> = []
    @ObservationIgnored private var openedSessions: Set<LocalSessionID> = []
    @ObservationIgnored private var backfilling: Set<LocalSessionID> = []
    @ObservationIgnored private var sessionsDirty = false
    @ObservationIgnored private var boardDirty = false
    /// Notifications received since the last flush; applied together at most once per frame.
    @ObservationIgnored private var pending: [LocalNotification] = []
    /// Per session, the fields changed here whose `sessions.update` has not finished yet.
    @ObservationIgnored private var pendingEdits: [LocalSessionID: LocalPendingSessionEdit] = [:]
    @ObservationIgnored private var editGeneration = 0
    @ObservationIgnored private var flushScheduled = false
    /// The user's pending messages per session as the daemon last listed them (`pendingMessages`
    /// shows the revealed ones).
    @ObservationIgnored private var inbox: [LocalSessionID: [LocalInboxEntry]] = [:]
    /// Pending items that may show. A message sent to an idle session is taken at once; it is
    /// only revealed while the session works, or when it is still pending a moment later, so it
    /// does not flash as pending before it shows as sent.
    @ObservationIgnored private var revealedInbox: Set<String> = []
    /// Bumped by every `inbox.changed` of a session, so an older `inbox.list` reply is dropped.
    @ObservationIgnored private var inboxGenerations: [LocalSessionID: Int] = [:]
    /// False once the daemon answered `inbox.list` with `method_not_found` (an older daemon):
    /// no pending rows, no errors. Reset on every connection.
    @ObservationIgnored private(set) var inboxSupported = true

    #if !os(macOS)
    /// A store over any client.
    init(client: LocalClient) {
        self.client = client
    }
    #else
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
            do {
                if policy.mayLaunch { try await launcher.ensureRunning() }
                let transport = try await UnixSocketTransport.connect(path: socketPath)
                policy.problem = nil
                return transport
            } catch let error as LocalDaemonLauncher.LaunchError {
                policy.problem = error
                throw error
            }
        })
        return LocalAgentStore(client: client, launchPolicy: policy)
    }
    #endif

    /// A store over a scripted transport (demo mode and tests).
    public static func scripted(connector: @escaping LocalClient.Connector) -> LocalAgentStore {
        LocalAgentStore(client: LocalClient(connector: connector, backoff: LocalBackoff(base: .milliseconds(50), maximum: .seconds(1))))
    }

    // MARK: Derived

    public var tasks: [LocalTaskInfo] { board.all }
    public var selectedSession: LocalSessionInfo? { selectedSessionId.flatMap { directory[$0] } }

    /// Folder a new session starts in without asking: the selected session's, else the most
    /// recently active one's. Nil when there is no session yet.
    public var defaultFolder: URL? {
        (selectedSession ?? sessions.first).map { URL(fileURLWithPath: $0.folder, isDirectory: true) }
    }

    public func session(_ id: LocalSessionID) -> LocalSessionInfo? { directory[id] }

    public func transcript(for sessionId: LocalSessionID) -> LocalTranscript {
        transcriptStates[sessionId]?.transcript ?? LocalTranscript(sessionId: sessionId)
    }

    /// A session's rows, observed apart from its live text.
    public func transcriptItems(for sessionId: LocalSessionID) -> [LocalTranscriptItem] {
        transcriptStates[sessionId]?.items ?? []
    }

    /// A session's rows as shown (quiet steps grouped), observed apart from its live text.
    public func transcriptSegments(for sessionId: LocalSessionID) -> [LocalTranscriptSegment] {
        transcriptStates[sessionId]?.segments ?? []
    }

    /// A session's running turn, observed apart from its live text.
    public func runningTurnId(for sessionId: LocalSessionID) -> LocalTurnID? {
        transcriptStates[sessionId]?.runningTurnId
    }

    /// A session's file edits for the Changes pane, observed apart from its live text.
    public func transcriptChanges(for sessionId: LocalSessionID) -> [LocalFileChange] {
        transcriptStates[sessionId]?.changes ?? []
    }

    /// The observable state of a session's transcript, created on first use.
    func transcriptState(for sessionId: LocalSessionID) -> LocalTranscriptState {
        if let state = transcriptStates[sessionId] { return state }
        let state = LocalTranscriptState(sessionId: sessionId)
        transcriptStates[sessionId] = state
        return state
    }

    /// Recomputes the stored derived values after the directory or the board changed.
    func refreshDerived() {
        if sessionsDirty {
            sessionsDirty = false
            let sorted = directory.sorted
            if sorted != sessions { sessions = sorted }
        }
        if boardDirty {
            boardDirty = false
            let bySession = board.activeCountBySession
            if bySession != activeTaskCountBySession { activeTaskCountBySession = bySession }
            let count = bySession.values.reduce(0, +)
            if count != activeTaskCount { activeTaskCount = count }
        }
    }

    // MARK: Connection

    /// Connects (once). With `launchDaemon`, a daemon that is not running is started; without
    /// it, the store only attaches to one that is already up (used by the menu bar and intents).
    public func connect(launchDaemon: Bool) {
        #if os(macOS)
        let newlyAllowed = launchDaemon && launchPolicy?.mayLaunch == false
        if launchDaemon { launchPolicy?.mayLaunch = true }
        #else
        let newlyAllowed = false
        #endif
        if !started {
            started = true
            consumer = Task { [weak self, client] in
                for await notification in client.notifications {
                    self?.enqueue(notification)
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

    #if os(macOS)
    /// Forgets the last launch failure and tries to connect (and start the daemon) right away.
    public func retryLaunch() {
        launchPolicy?.problem = nil
        launchProblem = nil
        guard started else { return connect(launchDaemon: true) }
        launchPolicy?.mayLaunch = true
        Task { [client] in
            await client.stop()
            await client.start()
        }
    }
    #endif

    /// Closes the connection and keeps it closed until `resumeConnection()` (a remote computer
    /// while the app is in the background).
    func suspendConnection() {
        lifecycle = Task { [client, lifecycle] in
            await lifecycle?.value
            await client.stop()
        }
    }

    /// Connects again now, without waiting for the backoff. Subscriptions are re-sent.
    func resumeConnection() {
        guard started else { return connect(launchDaemon: false) }
        lifecycle = Task { [client, lifecycle] in
            await lifecycle?.value
            await client.stop()
            await client.start()
        }
    }

    /// Closes the connection (sign-out).
    public func disconnect() {
        Task { [client] in await client.stop() }
    }

    /// Shortest time between two flushes: one display refresh. Deltas arrive up to a few hundred
    /// times a second; views only need them once per frame.
    static let flushInterval: Duration = .milliseconds(16)
    /// While no window of the app is visible, nothing is drawn; updates are applied less often.
    static let hiddenFlushInterval: Duration = .milliseconds(100)

    /// Queues a notification from the client and schedules one flush for everything queued.
    private func enqueue(_ notification: LocalNotification) {
        pending.append(notification)
        guard !flushScheduled else { return }
        flushScheduled = true
        let interval = Self.isAppVisible ? Self.flushInterval : Self.hiddenFlushInterval
        Task { [weak self] in
            try? await Task.sleep(for: interval)
            self?.flushPending()
        }
    }

    private static var isAppVisible: Bool {
        #if canImport(AppKit)
        guard let app = NSApp else { return true }
        return app.isActive || app.occlusionState.contains(.visible)
        #else
        return true
        #endif
    }

    /// Applies every queued notification, in order, in one main-actor turn, so observers see one
    /// change for the whole batch.
    func flushPending() {
        flushScheduled = false
        guard !pending.isEmpty else { return }
        let batch = pending
        pending.removeAll(keepingCapacity: true)
        apply(batch)
    }

    /// Routes one notification to the reducers. Internal so tests can drive it directly.
    func apply(_ notification: LocalNotification) {
        apply(CollectionOfOne(notification))
    }

    /// Routes notifications to the reducers, mutating in place. Consecutive events of one session
    /// are applied together.
    func apply(_ notifications: some Collection<LocalNotification>) {
        var gaps: Set<LocalSessionID> = []
        var runSession: LocalSessionID?
        var run: [LocalEvent] = []
        func endRun() {
            guard let sessionId = runSession, !run.isEmpty else { return }
            consumePending(sessionId, takenBy: run)
            let state = transcriptState(for: sessionId)
            state.apply(run)
            if state.transcript.hasGap { gaps.insert(sessionId) }
            run.removeAll(keepingCapacity: true)
            runSession = nil
        }
        for notification in notifications {
            if case .event(let event) = notification {
                if runSession != event.sessionId { endRun() }
                runSession = event.sessionId
                run.append(event)
                continue
            }
            endRun()
            switch notification {
            case .event:
                break
            case .streamDelta(let delta):
                transcriptState(for: delta.sessionId).apply(delta)
            case .sessionChanged(let session):
                receive(session)
            case .taskChanged(let task):
                board.upsert(task)
            case .inboxChanged(let changed):
                inboxGenerations[changed.sessionId, default: 0] += 1
                receiveInbox(changed.items, for: changed.sessionId)
            case .schedulesChanged(let list):
                schedules.apply(list)
            #if os(macOS)
            case .remoteChanged(let status):
                remote.apply(status)
            #endif
            case .connection(let state):
                connection = state
                #if os(macOS)
                // The first list is the baseline that later finished runs are compared with.
                if state.isConnected { Task { await schedules.refresh() } }
                if state.isConnected { Task { await remote.refresh() } }
                #endif
                if !state.isConnected { warmPages.removeAll() }
                #if os(macOS)
                let problem = state.isConnected ? nil : launchPolicy?.problem
                if problem != launchProblem { launchProblem = problem }
                #endif
                if state.isConnected {
                    for (id, state) in transcriptStates where state.loadError != nil { open(id) }
                    // The daemon may have been replaced by a newer one.
                    inboxSupported = true
                    Task { await reload() }
                    onConnected?()
                }
            case .remoteAccessChanged(let info):
                onRemoteAccess?(info)
            case .unknown:
                break
            }
        }
        endRun()
        refreshDerived()
        for sessionId in gaps where openedSessions.contains(sessionId) { backfill(sessionId) }
    }

    /// Reads the lists again and the live text of opened sessions (deltas are not replayed).
    func reload() async {
        do {
            if !subscribedGlobally {
                subscribedGlobally = true
                try await client.subscribe()
            }
            let listed = try await client.listSessions()
            directory.replaceAll(listed)
            hasListed = true
            for session in listed where pendingEdits[session.id] != nil { receive(session) }
            board.replaceAll(try await client.listTasks(LocalTasksListParams(includeFinished: true)))
            refreshDerived()
            if selectedSessionId == nil { selectedSessionId = sessions.first(where: initialSessionFilter ?? { _ in true })?.id }
            let recent = sessions.prefix(4).filter { $0.id != selectedSessionId && $0.state == .idle }.prefix(2)
            Task(priority: .utility) { [weak self] in
                try? await Task.sleep(for: .milliseconds(450))
                for session in recent { await self?.preload(session.id) }
            }
            for sessionId in openedSessions {
                await refreshLiveText(sessionId)
                await refreshPending(sessionId)
            }
        } catch {
            report(error)
        }
    }

    // The daemon expands to a complete turn. Keep first paint small and amortize older reads.
    static let tailSize: UInt32 = 64
    private typealias PageRead = Task<(value: LocalEventsListResult, bytes: Int), Error>
    @ObservationIgnored private var warming: (id: LocalSessionID, read: PageRead)?
    @ObservationIgnored private var warmPages: [LocalEventsListResult] = []

    /// Only idle sessions, one speculative request at a time. No subscription or transcript
    /// state until selection. A click during the read joins it, inheriting foreground priority.
    func preload(_ id: LocalSessionID) async {
        guard connection.isConnected, warming == nil, transcriptStates[id] == nil,
              let info = directory[id], info.state == .idle, info.lastSeq > 0,
              !warmPages.contains(where: { $0.events.last?.sessionId == id && $0.events.last?.seq == info.lastSeq })
        else { return }
        let read = Task(priority: .utility) { [client] in
            try await client.historyPage(LocalEventsListParams(sessionId: id, beforeSeq: 0, limit: Self.tailSize))
        }
        warming = (id, read)
        defer { warming = nil }
        guard let result = try? await read.value, result.bytes <= 512 * 1024,
              result.value.events.count <= 200, connection.isConnected, transcriptStates[id] == nil,
              result.value.events.last?.seq == info.lastSeq, directory[id]?.lastSeq == info.lastSeq else { return }
        warmPages.removeAll { $0.events.last?.sessionId == id }
        if warmPages.count >= 3 { warmPages.removeFirst() }
        warmPages.append(result.value)
    }

    /// Events per earlier page.
    static let openPageSize: UInt32 = 200

    /// Loads the page of events before the ones held (the reader scrolled to the top). Does
    /// nothing while a page is on its way or when there is nothing older.
    public func loadEarlier(_ sessionId: LocalSessionID) {
        let state = transcriptState(for: sessionId)
        guard state.hasEarlier, !loadingEarlier.contains(sessionId),
              let first = state.transcript.firstHeldSeq else { return }
        state.earlierError = nil
        loadingEarlier.insert(sessionId)
        Task {
            defer { loadingEarlier.remove(sessionId) }
            let page: LocalEventsListResult
            do {
                page = try await client.listEvents(LocalEventsListParams(sessionId: sessionId, beforeSeq: first, limit: Self.openPageSize))
            } catch {
                state.earlierError = Self.message(for: error)
                return
            }
            let more = page.hasMore && (page.events.first?.seq ?? 1) > 1
            guard !page.events.isEmpty else { state.endEarlier(); return }
            state.prepend(page.events, hasEarlier: more)
        }
    }

    /// False from selecting a session until its latest events are in.
    public func isLoaded(_ sessionId: LocalSessionID) -> Bool {
        transcriptStates[sessionId]?.isLoaded ?? false
    }

    /// Sessions whose earlier page is being read.
    private var loadingEarlier: Set<LocalSessionID> = []

    /// Subscribes to a session's events (replaying what this client has not seen) once. Used by
    /// windows that show a session other than the selected one.
    public func open(_ sessionId: LocalSessionID) {
        guard !openedSessions.contains(sessionId), openingSessions.insert(sessionId).inserted else { return }
        let state = transcriptState(for: sessionId)
        state.loadError = nil
        if let index = warmPages.firstIndex(where: { $0.events.last?.sessionId == sessionId }) {
            let page = warmPages.remove(at: index)
            if let info = directory[sessionId], info.state == .idle, page.events.last?.seq == info.lastSeq,
               state.transcript.lastSeq == 0 {
                state.install(page)
            }
        }
        let pendingRead = warming?.id == sessionId ? warming?.read : nil
        Task {
            defer { openingSessions.remove(sessionId) }
            for attempt in 0...1 {
                do {
                    if !state.isLoaded {
                        if state.transcript.lastSeq > 0 {
                            state.markLoaded()
                        } else if let pendingRead, attempt == 0, let result = try? await pendingRead.value,
                                  let info = directory[sessionId], result.value.events.last?.seq == info.lastSeq {
                            state.install(result.value)
                        } else {
                            let page = try await client.listEvents(LocalEventsListParams(
                                sessionId: sessionId, beforeSeq: 0, limit: Self.tailSize))
                            state.install(page)
                        }
                    }
                    try await client.subscribe(sessionId: sessionId, afterSeq: state.transcript.lastSeq)
                    openedSessions.insert(sessionId)
                    await refreshLiveText(sessionId)
                    await refreshPending(sessionId)
                    return
                } catch {
                    if attempt == 0 && connection.isConnected {
                        try? await Task.sleep(for: .milliseconds(150))
                        continue
                    }
                    state.loadError = Self.message(for: error)
                }
            }
        }
    }

    private func refreshLiveText(_ sessionId: LocalSessionID) async {
        guard let result = try? await client.getSession(sessionId) else { return }
        receive(result.session)
        refreshDerived()
        transcriptState(for: sessionId).setLiveSnapshot(result.liveText)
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
                transcriptState(for: sessionId).apply(page.events)
                more = page.hasMore && !page.events.isEmpty
            }
        }
    }

    func report(_ error: Error) {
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
            refreshDerived()
            selectedSessionId = session.id
        } catch {
            report(error)
        }
    }

    /// Starts a session without selecting it (voice control runs it behind the scenes) and
    /// follows its transcript. Returns nil when the daemon refused.
    public func createQuietSession(in folder: URL, title: String?, preset: LocalPermissionPreset = .ask) async -> LocalSessionID? {
        do {
            let session = try await client.createSession(LocalSessionsCreateParams(cwd: folder.path, title: title, preset: preset))
            directory.upsert(session)
            refreshDerived()
            open(session.id)
            return session.id
        } catch {
            report(error)
            return nil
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

    /// Applies `change` locally, then sends `params`. Until the request finishes, the fields it
    /// sends keep their local value over copies from the daemon: a `session.changed` for an earlier
    /// update can arrive after this change and must not put the earlier values back. On failure
    /// those fields go back to the daemon's values.
    func update(_ sessionId: LocalSessionID, _ params: LocalSessionsUpdateParams, change: (inout LocalSessionInfo) -> Void) {
        guard let before = directory.patch(sessionId, change), let local = directory[sessionId] else { return }
        refreshDerived()
        editGeneration += 1
        let generation = editGeneration
        var edit = pendingEdits[sessionId] ?? LocalPendingSessionEdit(daemon: before, local: local)
        edit.local = local
        for field in LocalPendingSessionEdit.Field.sent(in: params) { edit.generations[field] = generation }
        pendingEdits[sessionId] = edit
        Task { [client] in
            do {
                try await client.updateSession(params)
                settle(sessionId, generation: generation, failed: false)
            } catch {
                settle(sessionId, generation: generation, failed: true)
                report(error)
            }
        }
    }

    /// Takes a copy of a session from the daemon, keeping the fields of unfinished updates.
    private func receive(_ session: LocalSessionInfo) {
        defer { revealPendingIfWorking(session.id) }
        guard var edit = pendingEdits[session.id] else { return directory.upsert(session) }
        if let current = directory[session.id], current.updatedAt > session.updatedAt { return }
        edit.daemon = session
        let shown = edit.overlay(on: session)
        pendingEdits[session.id] = edit.isEmpty ? nil : edit
        directory.upsert(shown)
    }

    /// Ends the fields an update request was the last to set. After a success the daemon's
    /// copies decide them again; after a failure they show the daemon's value at once.
    private func settle(_ sessionId: LocalSessionID, generation: Int, failed: Bool) {
        guard var edit = pendingEdits[sessionId] else { return }
        let fields = edit.generations.filter { $0.value == generation }.map(\.key)
        guard !fields.isEmpty else { return }
        for field in fields { edit.generations[field] = nil }
        pendingEdits[sessionId] = edit.isEmpty ? nil : edit
        guard failed, var shown = directory[sessionId] else { return }
        for field in fields { field.copy(from: edit.daemon, to: &shown) }
        directory.patch(sessionId) { $0 = shown }
        refreshDerived()
    }

    /// Answers an approval. `feedback` only goes with a rejection: the agent continues with it.
    public func respond(to approval: LocalApproval, in sessionId: LocalSessionID, with decision: LocalDecision, feedback: String? = nil) {
        let params = LocalApprovalsRespondParams(sessionId: sessionId, approvalId: approval.id, decision: decision,
                                                 feedback: decision == .reject ? feedback : nil)
        Task { [client] in
            do {
                let status = try await client.respond(params)
                if status != .answered { await staleApproval(approval.id, in: sessionId) }
            } catch let LocalClientError.rpc(rpc) where rpc.code == .notFound {
                // The daemon never heard of it (it restarted and lost the log of this approval).
                await staleApproval(approval.id, in: sessionId)
            } catch {
                report(error)
            }
        }
    }

    /// An approval card whose answer the daemon could not use. Closes it, reads what the session
    /// really did since (the turn may have gone on or ended) and says so in one line.
    private func staleApproval(_ approvalId: String, in sessionId: LocalSessionID) async {
        transcriptState(for: sessionId).closeApproval(approvalId)
        backfill(sessionId)
        await refreshLiveText(sessionId)
        lastError = String(localized: "That request was already answered or has expired.")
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

    // MARK: Pending messages

    /// The user's messages a session has not taken yet, oldest first.
    public func pendingMessages(for sessionId: LocalSessionID) -> [LocalInboxEntry] {
        pendingMessages[sessionId] ?? []
    }

    /// Whether the session is in the middle of a turn (or waiting for an answer in one).
    func isWorking(_ sessionId: LocalSessionID) -> Bool {
        if let state = directory[sessionId]?.state, state == .running || state == .waiting { return true }
        return transcriptStates[sessionId]?.runningTurnId != nil
    }

    /// Reads a session's pending messages with `inbox.list`. Silent on a daemon without it.
    func refreshPending(_ sessionId: LocalSessionID) async {
        guard inboxSupported else { return }
        let generation = inboxGenerations[sessionId, default: 0]
        do {
            let items = try await client.listInbox(sessionId)
            // An `inbox.changed` that arrived meanwhile is newer than this reply.
            guard inboxGenerations[sessionId, default: 0] == generation else { return }
            receiveInbox(items, for: sessionId)
        } catch where error.isMethodNotFound {
            inboxSupported = false
            for id in Array(inbox.keys) { receiveInbox([], for: id) }
        } catch {
            // Not connected or a transient failure: the next connection lists again.
        }
    }

    /// Takes a session's whole pending list from the daemon.
    func receiveInbox(_ items: [LocalInboxEntry], for sessionId: LocalSessionID) {
        let mine = items.filter(\.isFromUser)
        let gone = Set((inbox[sessionId] ?? []).map(\.id)).subtracting(mine.map(\.id))
        revealedInbox.subtract(gone)
        inbox[sessionId] = mine.isEmpty ? nil : mine
        if isWorking(sessionId) {
            revealedInbox.formUnion(mine.map(\.id))
        } else if mine.contains(where: { !revealedInbox.contains($0.id) }) {
            // Still pending a moment from now: the session is not going to take it by itself
            // (stopped, or held back), so show it.
            let ids = Set(mine.map(\.id))
            Task { [weak self] in
                try? await Task.sleep(for: Self.pendingRevealDelay)
                guard let self else { return }
                let still = Set((self.inbox[sessionId] ?? []).map(\.id)).intersection(ids)
                guard !still.isEmpty else { return }
                self.revealedInbox.formUnion(still)
                self.showPending(sessionId)
            }
        }
        showPending(sessionId)
    }

    /// How long a message sent to an idle session may stay pending before it shows as such.
    static let pendingRevealDelay: Duration = .milliseconds(600)

    private func revealPendingIfWorking(_ sessionId: LocalSessionID) {
        guard let items = inbox[sessionId], isWorking(sessionId),
              items.contains(where: { !revealedInbox.contains($0.id) }) else { return }
        revealedInbox.formUnion(items.map(\.id))
        showPending(sessionId)
    }

    private func showPending(_ sessionId: LocalSessionID) {
        let shown = (inbox[sessionId] ?? []).filter { revealedInbox.contains($0.id) }
        if shown != (pendingMessages[sessionId] ?? []) { pendingMessages[sessionId] = shown.isEmpty ? nil : shown }
    }

    /// A turn took pending messages: the `message` events come before the `inbox.changed` that
    /// removes them, so each one drops its pending row at once and the two never show together.
    private func consumePending(_ sessionId: LocalSessionID, takenBy events: [LocalEvent]) {
        guard var items = inbox[sessionId] else { return }
        var changed = false
        for event in events {
            guard case let .message(source, text, _) = event.body, source == .user || source == .remoteUser,
                  !event.isFromSubagent else { continue }
            // Replayed older messages with the same text are not this one.
            if let index = items.firstIndex(where: { $0.text == text && $0.source == source && event.at >= $0.createdAt }) {
                revealedInbox.remove(items[index].id)
                items.remove(at: index)
                changed = true
            }
        }
        guard changed else { return }
        inbox[sessionId] = items.isEmpty ? nil : items
        showPending(sessionId)
    }

    /// What became of a pending message the user acted on.
    public enum PendingOutcome: Equatable, Sendable {
        case done(LocalInboxEntry)
        /// The session took it first: it is already sent.
        case alreadySent
    }

    /// Cancels a pending message and returns it, so its text can go back to the composer.
    public func cancelPending(_ id: String, in sessionId: LocalSessionID) async throws -> PendingOutcome {
        do {
            let item = try await client.cancelInbox(LocalInboxItemRef(sessionId: sessionId, id: id))
            dropPending(id, in: sessionId)
            return .done(item)
        } catch let error as LocalClientError {
            guard case .rpc(let rpc) = error, rpc.code == .notFound else { throw error }
            dropPending(id, in: sessionId)
            return .alreadySent
        }
    }

    /// "Send now": the running turn takes the message before its next step.
    public func promotePending(_ id: String, in sessionId: LocalSessionID) async throws -> PendingOutcome {
        do {
            let item = try await client.promoteInbox(LocalInboxItemRef(sessionId: sessionId, id: id))
            if var items = inbox[sessionId], let index = items.firstIndex(where: { $0.id == id }) {
                items[index].delivery = item.delivery
                inbox[sessionId] = items
                showPending(sessionId)
            }
            return .done(item)
        } catch let error as LocalClientError {
            guard case .rpc(let rpc) = error, rpc.code == .notFound else { throw error }
            dropPending(id, in: sessionId)
            return .alreadySent
        }
    }

    private func dropPending(_ id: String, in sessionId: LocalSessionID) {
        guard var items = inbox[sessionId], let index = items.firstIndex(where: { $0.id == id }) else { return }
        items.remove(at: index)
        revealedInbox.remove(id)
        inbox[sessionId] = items.isEmpty ? nil : items
        showPending(sessionId)
    }
}

#if os(macOS)
/// Whether the connector may start the daemon. Shared with the connector closure.
final class LaunchPolicy: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    private var lastProblem: LocalDaemonLauncher.LaunchError?

    var mayLaunch: Bool {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }

    /// The launch error of the last connection attempt; nil after one that connected.
    var problem: LocalDaemonLauncher.LaunchError? {
        get { lock.lock(); defer { lock.unlock() }; return lastProblem }
        set { lock.lock(); lastProblem = newValue; lock.unlock() }
    }
}
#endif
/// The fields of a session changed locally and not yet settled by their `sessions.update`.
struct LocalPendingSessionEdit {
    enum Field: CaseIterable {
        case title, emoji, preset, provider, model, effort

        static func sent(in params: LocalSessionsUpdateParams) -> [Field] {
            var fields: [Field] = []
            if params.title != nil { fields.append(.title) }
            if params.emoji != nil { fields.append(.emoji) }
            if params.preset != nil { fields.append(.preset) }
            if params.provider != nil { fields.append(.provider) }
            if params.model != nil { fields.append(.model) }
            if params.effort != nil { fields.append(.effort) }
            return fields
        }

        func matches(_ a: LocalSessionInfo, _ b: LocalSessionInfo) -> Bool {
            switch self {
            case .title: a.title == b.title && a.titleSource == b.titleSource
            case .emoji: a.emoji == b.emoji
            case .preset: a.preset == b.preset
            case .provider: a.provider == b.provider
            case .model: a.model == b.model
            case .effort: a.effort == b.effort
            }
        }

        func copy(from source: LocalSessionInfo, to target: inout LocalSessionInfo) {
            switch self {
            case .title:
                target.title = source.title
                target.titleSource = source.titleSource
            case .emoji: target.emoji = source.emoji
            case .preset: target.preset = source.preset
            case .provider: target.provider = source.provider
            case .model: target.model = source.model
            case .effort: target.effort = source.effort
            }
        }
    }

    /// The latest copy from the daemon: what a failed field goes back to.
    var daemon: LocalSessionInfo
    /// The session as last changed here.
    var local: LocalSessionInfo
    /// Each pending field and the update that last set it.
    var generations: [Field: Int] = [:]

    var isEmpty: Bool { generations.isEmpty }

    /// `session` with the pending fields' local values. A field the daemon's copy already has
    /// stops being pending.
    mutating func overlay(on session: LocalSessionInfo) -> LocalSessionInfo {
        var shown = session
        for field in Array(generations.keys) {
            if field.matches(session, local) {
                generations[field] = nil
            } else {
                field.copy(from: local, to: &shown)
            }
        }
        return shown
    }
}
