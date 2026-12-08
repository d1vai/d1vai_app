import Foundation
import Observation

/// An image picked for the next prompt. Uploaded when the prompt is dispatched.
struct ChatAttachment: Identifiable, Equatable, Sendable {
    let id = UUID()
    var data: Data
    var filename: String
    var contentType: String
}

/// A prompt waiting for the workspace or for the current run to finish.
struct OutboxItem: Identifiable, Equatable, Sendable {
    let id = UUID()
    var text: String
    var attachments: [ChatAttachment]
}

/// State and behavior of one project's chat: history, the live stream, the cloud workspace,
/// the outbox, and model selection.
@MainActor
@Observable
final class ChatStore {
    enum HistoryPhase: Equatable {
        case loading, loaded
        case failed(APIError)
    }

    enum Connection: Equatable {
        case idle, connecting, connected, reconnecting
        /// The stream could not be restored; the user can retry.
        case lost
    }

    static let selectedModelKey = "d1v_selected_model"
    static let engineKey = "project_chat_engine_mode"
    static let staleRunWindow: TimeInterval = 15 * 60
    static let workspaceTimeout: TimeInterval = 180

    let project: Project

    // MARK: Observed state

    private(set) var transcript = ChatTranscript()
    /// Bumped whenever the transcript changes, so the list can follow the bottom.
    private(set) var revision = 0
    private(set) var historyPhase: HistoryPhase = .loading
    private(set) var hasMoreHistory = false
    private(set) var isLoadingMore = false

    private(set) var workspacePhase: WorkspacePhase = .unknown
    /// This month's cloud workspace hours are used up: history stays readable, sending is off.
    private(set) var hoursExhausted = false
    private(set) var workspaceFailure: String?

    private(set) var isSending = false
    private(set) var isRunning = false
    private(set) var isStopping = false
    private(set) var connection: Connection = .idle
    private(set) var outbox: [OutboxItem] = []

    private(set) var models: [ChatModel] = []
    private(set) var selectedModelID = ""
    private(set) var engine: ChatEngine

    private(set) var previewURL: URL?
    /// Bumped when a deployment finishes, so the preview reloads.
    private(set) var previewRevision = 0
    private(set) var deployment: DeploymentStatus?

    var draft: String {
        didSet { if draft != oldValue { persistDraft() } }
    }
    var attachments: [ChatAttachment] = []
    /// A one-off problem to show in an alert.
    var notice: String?

    /// Images of prompts sent from this device, shown until the uploaded URLs replace them.
    private(set) var localImages: [String: [Data]] = [:]

    var messages: [ChatMessage] { transcript.messages }

    // MARK: Dependencies and bookkeeping

    @ObservationIgnored private let chat: ChatService
    @ObservationIgnored private let workspace: WorkspaceService
    @ObservationIgnored private let projects: ProjectService
    @ObservationIgnored private let stream: ChatStreamProviding
    @ObservationIgnored private let membership: MembershipStore
    @ObservationIgnored private let defaults: UserDefaults

    @ObservationIgnored private var started = false
    @ObservationIgnored private var sessionId: String?
    @ObservationIgnored private var lastSessionModel: String?
    @ObservationIgnored private var lastSessionEngine: String?
    @ObservationIgnored private var oldestLoaded: Date?
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var streamGeneration = 0
    @ObservationIgnored private var warmupTask: Task<Void, Error>?
    @ObservationIgnored private var keepaliveTask: Task<Void, Never>?
    @ObservationIgnored private var lingerTask: Task<Void, Never>?
    @ObservationIgnored private var modelTask: Task<Void, Never>?
    @ObservationIgnored private var pendingDelta = ""
    @ObservationIgnored private var deltaFlushTask: Task<Void, Never>?
    @ObservationIgnored private var runEnded = true

    init(project: Project, api: APIClient, stream: ChatStreamProviding, membership: MembershipStore, defaults: UserDefaults = .standard) {
        self.project = project
        self.chat = ChatService(api: api)
        self.workspace = WorkspaceService(api: api)
        self.projects = ProjectService(api: api)
        self.stream = stream
        self.membership = membership
        self.defaults = defaults
        self.engine = ChatEngine(stored: defaults.string(forKey: ChatStore.engineKey))
        self.draft = defaults.string(forKey: ChatStore.draftKey(project.id)) ?? ""
        self.previewURL = project.preferredPreviewURL
    }

    static func draftKey(_ projectId: String) -> String { "project_chat_draft:\(projectId)" }

    // MARK: - Derived state

    var canCompose: Bool { !hoursExhausted }

    var canSend: Bool {
        canCompose && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    /// The send button turns into a stop button.
    var canStop: Bool { isRunning && !isSending && sessionId != nil }

    var selectedModel: ChatModel? { models.first { $0.id == selectedModelID } }

    var isWorkspaceStarting: Bool {
        switch workspacePhase {
        case .starting, .syncing: return true
        default: return warmupTask != nil
        }
    }

    // MARK: - Lifecycle

    /// Loads everything on first appearance and resumes polling on later ones.
    func appear() {
        if started {
            startKeepalive()
            if isRunning, streamTask == nil { Task { await resumeIfRunning() } }
            return
        }
        started = true
        Task { await loadHistory() }
        Task { await bootstrapWorkspace() }
    }

    func disappear() {
        keepaliveTask?.cancel()
        keepaliveTask = nil
        lingerTask?.cancel()
        closeStream()
    }

    /// Reacts to the plan changing (upgrade, or usage reaching the limit elsewhere).
    func entitlementChanged() {
        guard started else { return }
        if membership.canUseCloudWorkspace {
            if hoursExhausted {
                hoursExhausted = false
                workspacePhase = .unknown
                Task { await bootstrapWorkspace() }
            }
        } else {
            markHoursExhausted(refreshPlan: false)
        }
    }

    // MARK: - History

    func loadHistory() async {
        if messages.isEmpty { historyPhase = .loading }
        do {
            let entries = try await chat.history(projectId: project.id)
            let prepared = ChatPayloadParser.prepareHistory(entries)
            transcript.replaceMessages(ChatPayloadParser.mergeRefreshedHistory(prepared, local: messages))
            bump()
            historyPhase = .loaded
            hasMoreHistory = entries.count >= ChatService.historyPageSize
            oldestLoaded = entries.first?.createdAt

            let tail = ChatPayloadParser.historyTail(entries)
            if let session = tail.sessionId, !session.isEmpty {
                sessionId = session
                lastSessionModel = tail.model
                lastSessionEngine = tail.engine
            }
            let stale = tail.lastMeaningfulAt.map { Date().timeIntervalSince($0) > ChatStore.staleRunWindow } ?? false
            if !tail.endedRun, !stale, !isRunning {
                await resumeIfRunning()
            }
        } catch {
            let apiError = error.asAPIError
            if apiError.isCancelled { return }
            if messages.isEmpty { historyPhase = .failed(apiError) } else { historyPhase = .loaded }
        }
    }

    func loadMoreHistory() async {
        guard hasMoreHistory, !isLoadingMore, historyPhase == .loaded, let before = oldestLoaded else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let entries = try await chat.history(projectId: project.id, before: ChatStore.timestamp(before))
            let existing = Set(messages.map(\.id))
            let older = ChatPayloadParser.prepareHistory(entries).filter { !existing.contains($0.id) }
            let merged = ChatPayloadParser.mergeToolResults(ChatPayloadParser.prependOlder(older, current: messages))
            transcript.replaceMessages(ChatPayloadParser.dedupeRepeatedResults(merged))
            hasMoreHistory = entries.count >= ChatService.historyPageSize
            oldestLoaded = entries.first?.createdAt ?? oldestLoaded
        } catch {
            hasMoreHistory = false
        }
    }

    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    /// Reattaches to a run that is still going on the server.
    private func resumeIfRunning() async {
        guard let active = try? await chat.activeSession(projectId: project.id), active.isRunning else {
            if isRunning, streamTask == nil { finishRun() }
            return
        }
        sessionId = active.sessionId
        isRunning = true
        runEnded = false
        transcript.beginRun()
        openStream(sessionId: active.sessionId, url: active.websocketURL)
    }

    /// Manual retry after the connection was lost.
    func reconnect() {
        connection = .connecting
        Task {
            await loadHistory()
            if connection == .connecting { connection = .idle }
        }
    }

    // MARK: - Workspace

    private func bootstrapWorkspace() async {
        guard membership.canUseCloudWorkspace else {
            markHoursExhausted(refreshPlan: false)
            return
        }
        do {
            apply(try await workspace.status(projectId: project.id))
            if hoursExhausted { return }
            if workspacePhase != .ready {
                try await ensureWorkspaceReady()
            } else {
                workspaceBecameReady()
            }
        } catch {
            handleWorkspaceError(error)
        }
        startKeepalive()
    }

    private func apply(_ state: WorkspaceState) {
        let phase = state.phase
        if phase == .hoursExhausted {
            markHoursExhausted(refreshPlan: true)
            return
        }
        workspacePhase = phase
        if phase == .ready { workspaceFailure = nil }
    }

    private func markHoursExhausted(refreshPlan: Bool) {
        let wasExhausted = hoursExhausted
        hoursExhausted = true
        workspacePhase = .hoursExhausted
        workspaceFailure = nil
        warmupTask?.cancel()
        warmupTask = nil
        if refreshPlan, !wasExhausted {
            Task { await membership.refresh() }
        }
    }

    private func handleWorkspaceError(_ error: Error) {
        let apiError = error.asAPIError
        if case .workspaceHoursExhausted = apiError {
            markHoursExhausted(refreshPlan: true)
        } else if !apiError.isCancelled, !hoursExhausted {
            workspacePhase = .error
            workspaceFailure = apiError.userMessage
        }
    }

    /// Starts the workspace if needed and waits until the agent is reachable. Concurrent callers
    /// share one attempt.
    private func ensureWorkspaceReady() async throws {
        if hoursExhausted { throw APIError.workspaceHoursExhausted(message: "") }
        if workspacePhase == .ready { return }
        if let warmupTask {
            try await warmupTask.value
            return
        }
        let projectId = project.id
        let task = Task { [workspace] in
            let startedAt = Date()
            self.workspacePhase = .starting
            self.workspaceFailure = nil
            var state = try await workspace.discover(projectId: projectId)
            while !state.isReady {
                if state.phase == .hoursExhausted { throw APIError.workspaceHoursExhausted(message: state.errorMessage ?? "") }
                let elapsed = Date().timeIntervalSince(startedAt)
                if elapsed > ChatStore.workspaceTimeout {
                    throw APIError.transport(message: String(localized: "The cloud workspace is taking too long to start. Try again in a moment."))
                }
                try await Task.sleep(for: .seconds(WorkspaceService.pollDelay(elapsed: elapsed)))
                state = try await workspace.status(projectId: projectId)
            }
            self.apply(state)
        }
        warmupTask = task
        defer { warmupTask = nil }
        do {
            try await task.value
            workspaceBecameReady()
        } catch {
            handleWorkspaceError(error)
            throw error
        }
    }

    /// Retry after the workspace failed to start.
    func retryWorkspace() {
        Task {
            try? await ensureWorkspaceReady()
        }
    }

    private func workspaceBecameReady() {
        loadModelsIfNeeded()
        drainOutbox()
    }

    /// Periodic status call: keeps the workspace from idling out while the chat is open.
    private func startKeepalive() {
        guard keepaliveTask == nil, !hoursExhausted else { return }
        keepaliveTask = Task { [weak self] in
            while !Task.isCancelled {
                let delay: Duration
                switch self?.workspacePhase {
                case .ready?: delay = .seconds(600)
                case .standby?, .archived?, .error?: delay = .seconds(60)
                default: delay = .seconds(20)
                }
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self, !self.hoursExhausted, self.warmupTask == nil else { continue }
                do {
                    self.apply(try await self.workspace.status(projectId: self.project.id))
                    if self.workspacePhase == .ready { self.workspaceBecameReady() }
                } catch {
                    if case .workspaceHoursExhausted = error.asAPIError { self.markHoursExhausted(refreshPlan: true) }
                }
            }
        }
    }

    // MARK: - Models

    private func loadModelsIfNeeded() {
        guard models.isEmpty, modelTask == nil else { return }
        modelTask = Task { [weak self] in
            // The model list is served by the workspace, which may need a moment after it starts.
            for attempt in 0..<3 {
                guard let self, !Task.isCancelled else { return }
                if let config = try? await self.chat.modelConfig(), !config.availableModels.isEmpty {
                    self.models = config.availableModels
                    let cached = self.defaults.string(forKey: ChatStore.selectedModelKey) ?? ""
                    if config.availableModels.contains(where: { $0.id == cached }) {
                        self.selectedModelID = cached
                        if cached != config.model { try? await self.chat.setModel(cached) }
                    } else {
                        self.selectedModelID = config.model
                    }
                    break
                }
                try? await Task.sleep(for: .seconds(Double(attempt + 1) * 4))
            }
            self?.modelTask = nil
        }
    }

    func selectModel(_ id: String) {
        guard id != selectedModelID else { return }
        let previous = selectedModelID
        selectedModelID = id
        defaults.set(id, forKey: ChatStore.selectedModelKey)
        Task {
            do {
                try await chat.setModel(id)
            } catch {
                let apiError = error.asAPIError
                guard !apiError.isCancelled else { return }
                selectedModelID = previous
                defaults.set(previous, forKey: ChatStore.selectedModelKey)
                notice = apiError.userMessage
            }
        }
    }

    func selectEngine(_ engine: ChatEngine) {
        self.engine = engine
        defaults.set(engine.storedValue, forKey: ChatStore.engineKey)
    }

    // MARK: - Sending

    func addAttachment(data: Data, filename: String, contentType: String) {
        guard attachments.count < 4 else { return }
        attachments.append(ChatAttachment(data: data, filename: filename, contentType: contentType))
    }

    func removeAttachment(_ id: UUID) {
        attachments.removeAll { $0.id == id }
    }

    /// Sends the draft, or queues it while the workspace starts or a run is in progress.
    func send() {
        guard canSend else { return }
        let item = OutboxItem(text: draft.trimmingCharacters(in: .whitespacesAndNewlines), attachments: attachments)
        draft = ""
        attachments = []
        submit(item)
    }

    /// Sends a prompt directly (suggestions, retry).
    func send(text: String) {
        guard canCompose else { return }
        submit(OutboxItem(text: text, attachments: []))
    }

    private func submit(_ item: OutboxItem) {
        let busy = isRunning || isSending || !outbox.isEmpty || workspacePhase != .ready
        if busy {
            outbox.append(item)
            if workspacePhase != .ready, !isRunning, !isSending {
                Task {
                    try? await ensureWorkspaceReady()
                }
            }
        } else {
            dispatch(item)
        }
    }

    func cancelQueued(_ id: UUID) {
        outbox.removeAll { $0.id == id }
    }

    /// Puts a queued prompt back into the composer for editing.
    func editQueued(_ id: UUID) {
        guard let item = outbox.first(where: { $0.id == id }) else { return }
        outbox.removeAll { $0.id == id }
        draft = item.text
        attachments = item.attachments
    }

    private func drainOutbox() {
        guard !hoursExhausted, !isRunning, !isSending, workspacePhase == .ready, let next = outbox.first else { return }
        outbox.removeFirst()
        dispatch(next)
    }

    func retry(messageID: String) {
        guard let message = messages.first(where: { $0.id == messageID }), message.delivery == .failed, canCompose else { return }
        let text = message.contents.compactMap(\.plainText).joined(separator: "\n")
        let images = localImages[messageID] ?? []
        transcript.removeMessage(id: messageID)
        localImages[messageID] = nil
        submit(OutboxItem(text: text, attachments: images.enumerated().map {
            ChatAttachment(data: $0.element, filename: "image-\($0.offset + 1).jpg", contentType: "image/jpeg")
        }))
    }

    private var canContinueSession: Bool {
        guard let sessionId, !sessionId.isEmpty else { return false }
        return lastSessionModel == selectedModelID.nonEmptyOrNil && lastSessionEngine == engine.rawValue
    }

    private func dispatch(_ item: OutboxItem) {
        isSending = true
        isRunning = true
        isStopping = false
        runEnded = false
        lingerTask?.cancel()
        let messageID = transcript.appendUserMessage(item.text)
        if !item.attachments.isEmpty { localImages[messageID] = item.attachments.map(\.data) }
        bump()

        Task {
            do {
                var urls: [String] = []
                for attachment in item.attachments {
                    urls.append(try await chat.uploadImage(data: attachment.data, filename: attachment.filename, contentType: attachment.contentType))
                }
                try await ensureWorkspaceReady()
                let model = selectedModelID.nonEmptyOrNil
                let request = ExecuteSessionRequest(
                    prompt: ChatPayloadParser.composePrompt(item.text, imageURLs: urls),
                    continueSession: canContinueSession ? sessionId : nil,
                    model: model, engine: engine
                )
                let response = try await chat.execute(projectId: project.id, request: request)
                sessionId = response.sessionId
                lastSessionModel = model
                lastSessionEngine = engine.rawValue
                transcript.setDelivery(.sent, for: messageID)
                transcript.beginRun(turnId: response.turnId)
                isSending = false
                bump()
                openStream(sessionId: response.sessionId, url: response.websocketURL)
            } catch {
                isSending = false
                isRunning = false
                runEnded = true
                transcript.setDelivery(.failed, for: messageID)
                bump()
                let apiError = error.asAPIError
                if case .workspaceHoursExhausted = apiError {
                    markHoursExhausted(refreshPlan: true)
                } else if !apiError.isCancelled {
                    notice = apiError.userMessage
                }
            }
        }
    }

    // MARK: - Stopping

    /// Asks the server to cancel the running session.
    func stop() {
        guard canStop, !isStopping, let sessionId else { return }
        isStopping = true
        Task {
            do {
                try await chat.cancel(sessionId: sessionId)
            } catch {
                let apiError = error.asAPIError
                isStopping = false
                if !apiError.isCancelled { notice = apiError.userMessage }
                return
            }
            // The stream normally confirms with a `cancelled` frame; don't wait for it forever.
            try? await Task.sleep(for: .seconds(4))
            if isStopping, isRunning {
                flushDelta()
                transcript.markCancelled()
                bump()
                finishRun()
            }
        }
    }

    // MARK: - Stream

    private func openStream(sessionId: String, url: String?) {
        closeStream()
        transcript.beginSession(sessionId)
        streamGeneration += 1
        let generation = streamGeneration
        streamTask = Task { [weak self] in
            await self?.runStream(sessionId: sessionId, url: url, generation: generation)
        }
    }

    private func closeStream() {
        streamTask?.cancel()
        streamTask = nil
        flushDelta()
        if connection != .lost { connection = .idle }
    }

    private func runStream(sessionId: String, url: String?, generation: Int) async {
        var attempts = 0
        while !Task.isCancelled {
            connection = attempts == 0 ? .connecting : .reconnecting
            var rejected = false
            do {
                var first = true
                for try await frame in stream.frames(sessionId: sessionId, websocketURL: url) {
                    if Task.isCancelled { break }
                    if first {
                        first = false
                        attempts = 0
                        connection = .connected
                    }
                    handle(frame)
                }
            } catch let error as ChatStreamError where error != .disconnected {
                rejected = true
            } catch {}

            guard !Task.isCancelled, generation == streamGeneration else { return }
            flushDelta()
            if runEnded {
                connection = .idle
                break
            }
            attempts += 1
            if rejected || attempts > 3 {
                connectionLost()
                break
            }
            // 1 s, 2 s, 4 s.
            try? await Task.sleep(for: .seconds(Double(1 << (attempts - 1))))
        }
        if generation == streamGeneration { streamTask = nil }
    }

    private func connectionLost() {
        connection = .lost
        isRunning = false
        isStopping = false
        runEnded = true
        transcript.settleRunningTools()
        bump()
    }

    private func handle(_ frame: JSONValue) {
        let type = ChatPayloadParser.frameType(frame)
        if type == "content_block_delta" || type == "message_delta" {
            guard let delta = ChatPayloadParser.deltaText(frame), !delta.isEmpty else { return }
            pendingDelta += delta
            // Tokens arrive faster than the screen needs to redraw.
            if deltaFlushTask == nil {
                deltaFlushTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(50))
                    guard !Task.isCancelled else { return }
                    self?.deltaFlushTask = nil
                    self?.flushDelta()
                }
            }
            return
        }
        flushDelta()
        let events = transcript.apply(frame)
        bump()
        for event in events { process(event) }
    }

    private func flushDelta() {
        deltaFlushTask?.cancel()
        deltaFlushTask = nil
        guard !pendingDelta.isEmpty else { return }
        transcript.appendDelta(pendingDelta)
        pendingDelta = ""
        bump()
    }

    private func process(_ event: ChatTranscript.Event) {
        switch event {
        case .activity:
            break
        case .finished, .failed, .cancelled:
            finishRun()
        case .connectionRefused:
            connectionLost()
        case .deployment(let status):
            deployment = status
            if status.phase == .succeeded {
                if let raw = status.url, let url = URL(string: raw.contains("://") ? raw : "https://\(raw)") {
                    previewURL = url
                }
                previewRevision += 1
                Task { await refreshProject() }
            }
        }
    }

    private func finishRun() {
        runEnded = true
        isRunning = false
        isStopping = false
        isSending = false
        // Commits and deployment updates can still follow the result for a while.
        lingerTask?.cancel()
        let generation = streamGeneration
        lingerTask = Task { [weak self] in
            var waited = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                waited += 10
                guard let self, !Task.isCancelled, generation == self.streamGeneration else { return }
                if self.deployment?.phase.isInProgress == true, waited < 300 { continue }
                if !self.isRunning { self.closeStream() }
                return
            }
        }
        drainOutbox()
    }

    private func refreshProject() async {
        guard let fresh = try? await projects.project(id: project.id) else { return }
        if previewURL == nil { previewURL = fresh.preferredPreviewURL }
    }

    // MARK: - Helpers

    private func bump() {
        revision &+= 1
    }

    private func persistDraft() {
        let key = ChatStore.draftKey(project.id)
        if draft.isEmpty {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(draft, forKey: key)
        }
    }
}
