import Foundation

/// Connection state of a `LocalClient`, as shown in the workbench.
public enum LocalConnectionState: Equatable, Sendable {
    case idle
    case connecting
    /// `hello` succeeded.
    case connected(daemonVersion: String)
    /// The connection dropped or could not be made; the client tries again after a backoff.
    case reconnecting(attempt: Int)
    /// The daemon speaks another protocol version. The client stops; the daemon must be replaced.
    case incompatible(daemonProtocol: UInt32)
    case stopped

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

/// What the daemon pushes to the client.
public enum LocalNotification: Equatable, Sendable {
    case event(LocalEvent)
    case streamDelta(LocalStreamDelta)
    case sessionChanged(LocalSessionInfo)
    case taskChanged(LocalTaskInfo)
    /// A session's pending messages changed (`inbox.changed`).
    case inboxChanged(LocalInboxChanged)
    /// The scheduled tasks or their runs changed (`schedules.changed`).
    case schedulesChanged(LocalSchedulesList)
    #if os(macOS)
    /// Cloud Computer changed (`remote.changed`).
    case remoteChanged(LocalRemoteStatus)
    #endif
    /// This device's access on a remote computer changed (`remote.access_changed`).
    case remoteAccessChanged(RemoteSelfInfo)
    /// The connection changed state. After `.connected` the client has already re-sent its
    /// subscriptions; observers reload lists and live text (deltas are not replayed).
    case connection(LocalConnectionState)
    /// A notification this client does not know.
    case unknown(method: String)
}

/// Failures of a call through `LocalClient`.
public enum LocalClientError: Error, Equatable, Sendable {
    case notConnected
    case timedOut(method: String)
    /// The connection closed before the reply arrived.
    case disconnected
    /// The daemon answered with an error.
    case rpc(LocalRPCError)
    case versionMismatch(daemonProtocol: UInt32)
    /// The reply did not have the expected shape.
    case invalidReply(method: String)
}

/// Delay before reconnect attempt `n`: exponential from `base`, capped at `maximum`.
public struct LocalBackoff: Equatable, Sendable {
    public var base: Duration
    public var maximum: Duration

    public init(base: Duration = .milliseconds(250), maximum: Duration = .seconds(8)) {
        self.base = base
        self.maximum = maximum
    }

    /// `attempt` counts from 1.
    public func delay(forAttempt attempt: Int) -> Duration {
        let exponent = min(max(attempt - 1, 0), 20)
        let delay = base * (1 << exponent)
        return min(delay, maximum)
    }
}

/// Answers `provider.call` requests from the daemon (tools the app offers).
public typealias LocalProviderHandler = @Sendable (LocalProviderCall) async throws -> LocalProviderResult

/// JSON-RPC client of the local daemon.
///
/// Correlates requests and responses by id (with a timeout per call), performs the `hello`
/// handshake, answers daemon → client requests through a registered provider handler,
/// publishes notifications on `notifications`, and reconnects with backoff. Subscriptions made
/// with `subscribe(sessionId:afterSeq:)` are remembered and re-sent after a reconnect, with
/// `after_seq` set to the last event seen, so no durable event is missed.
public actor LocalClient {
    public typealias Connector = @Sendable () async throws -> any LocalTransport

    /// Notifications and connection changes, for one consumer (`LocalAgentStore`).
    public nonisolated let notifications: AsyncStream<LocalNotification>
    private let notificationSink: AsyncStream<LocalNotification>.Continuation

    public private(set) var state: LocalConnectionState = .idle
    /// `hello` result of the current connection.
    public private(set) var daemon: LocalHelloResult?

    private let connector: Connector
    private let clientName: String
    private let clientVersion: String
    private let requestTimeout: Duration
    private let helloTimeout: Duration
    private let backoff: LocalBackoff

    private var transport: (any LocalTransport)?
    private var connectionTask: Task<Void, Never>?
    private var nextId: UInt64 = 1
    private var pending: [UInt64: ReplySlot] = [:]
    private var providerHandler: LocalProviderHandler?
    /// Subscriptions to replay after a reconnect: session id ("" for the all-sessions one) → last seq seen.
    private var subscriptions: [String: UInt64] = [:]
    private var registeredProviders: [String: LocalProvidersRegisterParams] = [:]

    public init(connector: @escaping Connector, clientName: String = "app", clientVersion: String = LocalClient.appVersion,
                requestTimeout: Duration = .seconds(15), backoff: LocalBackoff = LocalBackoff(), helloTimeout: Duration = .seconds(5)) {
        self.helloTimeout = helloTimeout
        self.connector = connector
        self.clientName = clientName
        self.clientVersion = clientVersion
        self.requestTimeout = requestTimeout
        self.backoff = backoff
        (notifications, notificationSink) = AsyncStream.makeStream(of: LocalNotification.self)
    }

    /// The app's marketing version, sent in `hello`.
    public static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    // MARK: Lifecycle

    /// Starts connecting, and keeps reconnecting until `stop()`. Does nothing when already started.
    public func start() {
        guard connectionTask == nil else { return }
        connectionTask = Task { await self.run() }
    }

    /// Closes the connection and stops reconnecting.
    public func stop() {
        connectionTask?.cancel()
        connectionTask = nil
        transport?.close()
        transport = nil
        failPending(.disconnected)
        setState(.stopped)
    }

    /// Answers `provider.call` requests. Without a handler they fail with `unavailable`.
    public func setProviderHandler(_ handler: LocalProviderHandler?) {
        providerHandler = handler
    }

    private func setState(_ state: LocalConnectionState) {
        guard self.state != state else { return }
        self.state = state
        notificationSink.yield(.connection(state))
    }

    private func run() async {
        var attempt = 0
        while !Task.isCancelled {
            setState(attempt == 0 ? .connecting : .reconnecting(attempt: attempt))
            // This loop's own connection: after `stop()` and `start()` a newer loop may own
            // `self.transport`, which this one must not touch.
            var current: (any LocalTransport)?
            do {
                let transport = try await connector()
                current = transport
                try Task.checkCancellation()
                self.transport = transport
                let reader = Task { [weak self] in
                    do {
                        for try await line in transport.lines() {
                            await self?.handle(line: line)
                        }
                    } catch {}
                    await self?.connectionEnded(transport)
                }
                let hello = try await self.hello()
                guard hello.protocol == LocalProtocol.version else {
                    throw LocalClientError.versionMismatch(daemonProtocol: hello.protocol)
                }
                try Task.checkCancellation()
                daemon = hello
                attempt = 0
                await restoreAfterConnect()
                if !Task.isCancelled { setState(.connected(daemonVersion: hello.daemonVersion)) }
                await reader.value
            } catch {
                drop(current)
                if Task.isCancelled { return }
                var incompatible: UInt32?
                if case LocalClientError.versionMismatch(let version) = error { incompatible = version }
                if case LocalClientError.rpc(let rpc) = error, rpc.code == .versionMismatch { incompatible = 0 }
                if let incompatible {
                    setState(.incompatible(daemonProtocol: incompatible))
                    connectionTask = nil
                    return
                }
            }
            if Task.isCancelled { return }
            attempt += 1
            setState(.reconnecting(attempt: attempt))
            try? await Task.sleep(for: backoff.delay(forAttempt: attempt))
        }
    }

    /// Closes a connection of this client, and forgets it if it is still the current one.
    private func drop(_ connection: (any LocalTransport)?) {
        guard let connection else { return }
        connection.close()
        if transport === connection {
            transport = nil
            failPending(.disconnected)
        }
    }

    private func connectionEnded(_ ended: any LocalTransport) {
        guard transport === ended else { return }
        transport = nil
        failPending(.disconnected)
    }

    /// Re-sends subscriptions and provider registrations on a fresh connection.
    private func restoreAfterConnect() async {
        for (sessionId, afterSeq) in subscriptions.sorted(by: { $0.key < $1.key }) {
            let params = LocalEventsSubscribeParams(sessionId: sessionId.isEmpty ? nil : sessionId, afterSeq: sessionId.isEmpty ? 0 : afterSeq)
            _ = try? await call(LocalMethod.eventsSubscribe, params, as: LocalEmpty.self)
        }
        for params in registeredProviders.values {
            _ = try? await call(LocalMethod.providersRegister, params, as: LocalEmpty.self)
        }
    }

    // MARK: Incoming frames

    func handle(line: String) async {
        let data = Data(line.utf8)
        // One pass: the header and, for a notification, its params.
        guard let incoming = try? JSONDecoder().decode(LocalIncomingFrame.self, from: data) else { return }
        switch incoming.frame {
        case let .response(id, error):
            guard let slot = pending.removeValue(forKey: id) else { return }
            if let error { slot.fulfill(.failure(LocalClientError.rpc(error))) } else { slot.fulfill(.success(data)) }
        case .notification:
            if let notification = incoming.notification {
                if case .event(let event) = notification { noteSeen(event) }
                notificationSink.yield(notification)
            }
        case let .request(id, method):
            // A provider call can take a while (a browser action); keep reading meanwhile.
            Task { await self.answer(id: id, method: method, line: data) }
        }
    }

    /// Decodes a notification line the way `handle(line:)` does. Nil for other frames, unreadable
    /// lines and malformed bodies. Used by the performance tests.
    static func decodeIncoming(_ data: Data) -> LocalNotification? {
        guard let incoming = try? JSONDecoder().decode(LocalIncomingFrame.self, from: data),
              case .notification = incoming.frame else { return nil }
        return incoming.notification
    }

    /// Decodes a notification line. Returns nil when a known notification has a malformed body.
    static func decodeNotification(method: String, line: Data) -> LocalNotification? {
        switch method {
        case LocalNotificationMethod.event:
            return (try? LocalParams<LocalEvent>.decode(line)).map(LocalNotification.event)
        case LocalNotificationMethod.streamDelta:
            return (try? LocalParams<LocalStreamDelta>.decode(line)).map(LocalNotification.streamDelta)
        case LocalNotificationMethod.sessionChanged:
            return (try? LocalParams<LocalSessionInfo>.decode(line)).map(LocalNotification.sessionChanged)
        case LocalNotificationMethod.taskChanged:
            return (try? LocalParams<LocalTaskInfo>.decode(line)).map(LocalNotification.taskChanged)
        case LocalNotificationMethod.inboxChanged:
            return (try? LocalParams<LocalInboxChanged>.decode(line)).map(LocalNotification.inboxChanged)
        case "schedules.changed":
            return (try? LocalParams<LocalSchedulesList>.decode(line)).map(LocalNotification.schedulesChanged)
        #if os(macOS)
        case LocalNotificationMethod.remoteChanged:
            return (try? LocalParams<LocalRemoteStatus>.decode(line)).map(LocalNotification.remoteChanged)
        #endif
        case "remote.access_changed":
            return (try? LocalParams<RemoteSelfInfo>.decode(line)).map(LocalNotification.remoteAccessChanged)
        default:
            return .unknown(method: method)
        }
    }

    private func noteSeen(_ event: LocalEvent) {
        if let seen = subscriptions[event.sessionId], event.seq > seen {
            subscriptions[event.sessionId] = event.seq
        }
    }

    private func answer(id: UInt64, method: String, line: Data) async {
        let reply: String?
        if method == LocalProviderMethod.call {
            if let handler = providerHandler {
                do {
                    let call = try LocalParams<LocalProviderCall>.decode(line)
                    let result = try await handler(call)
                    reply = try? LocalFrameEncoder.response(id: id, result: result)
                } catch let error as LocalRPCError {
                    reply = try? LocalFrameEncoder.errorResponse(id: id, error: error)
                } catch is DecodingError {
                    reply = try? LocalFrameEncoder.errorResponse(id: id, error: LocalRPCError(code: .invalidParams, message: "malformed provider.call params"))
                } catch {
                    reply = try? LocalFrameEncoder.errorResponse(id: id, error: LocalRPCError(code: .internal, message: error.localizedDescription))
                }
            } else {
                reply = try? LocalFrameEncoder.errorResponse(id: id, error: LocalRPCError(code: .unavailable, message: "no provider registered in this app"))
            }
        } else {
            reply = try? LocalFrameEncoder.errorResponse(id: id, error: LocalRPCError(code: .methodNotFound, message: method))
        }
        if let reply, let transport { try? await transport.send(reply) }
    }

    // MARK: Calls

    /// Sends a request and waits for its reply. `R` is `LocalEmpty` for methods that return nothing.
    public func call<P: Encodable & Sendable, R: Decodable & Sendable>(_ method: String, _ params: P?, as type: R.Type = R.self,
                                                                      timeout: Duration? = nil) async throws -> R {
        try await measuredCall(method, params, as: type, timeout: timeout).value
    }

    /// Count wire bytes before decoding so speculative history needs no second encoding.
    private func measuredCall<P: Encodable & Sendable, R: Decodable & Sendable>(
        _ method: String, _ params: P?, as type: R.Type, timeout: Duration? = nil
    ) async throws -> (value: R, bytes: Int) {
        guard let transport else { throw LocalClientError.notConnected }
        let id = nextId
        nextId += 1
        let line = try LocalFrameEncoder.request(id: id, method: method, params: params)
        let slot = ReplySlot()
        pending[id] = slot
        let limit = timeout ?? requestTimeout
        let timer = Task { [weak self] in
            try? await Task.sleep(for: limit)
            if !Task.isCancelled { await self?.expire(id: id, method: method) }
        }
        defer { timer.cancel() }
        do {
            try await transport.send(line)
        } catch {
            pending[id] = nil
            throw LocalClientError.disconnected
        }
        let data = try await slot.wait()
        do {
            return (try LocalResult<R>.decode(data), data.count)
        } catch {
            throw LocalClientError.invalidReply(method: method)
        }
    }

    private func expire(id: UInt64, method: String) {
        pending.removeValue(forKey: id)?.fulfill(.failure(LocalClientError.timedOut(method: method)))
    }

    private func failPending(_ error: LocalClientError) {
        let slots = pending.values
        pending.removeAll()
        for slot in slots { slot.fulfill(.failure(error)) }
    }

    // MARK: Methods (method.rs)

    /// The handshake. Called by the connection loop; exposed for tests.
    public func hello() async throws -> LocalHelloResult {
        try await call(LocalMethod.hello, LocalHelloParams(client: clientName, clientVersion: clientVersion), timeout: helloTimeout)
    }

    /// What this connection may do; only a remote connection asks.
    public func remoteSelf() async throws -> RemoteSelfInfo {
        try await call("remote.self", Optional<LocalEmpty>.none, as: RemoteSelfInfo.self)
    }

    public func listSessions(includeArchived: Bool = false) async throws -> [LocalSessionInfo] {
        try await call(LocalMethod.sessionsList, LocalSessionsListParams(includeArchived: includeArchived), as: LocalSessionsListResult.self).sessions
    }

    /// Creates a session. `method.rs` names no result type; this accepts a `SessionInfo`, a
    /// `{session: SessionInfo}` object or a `SessionRef` (then reads the session with `sessions.get`).
    public func createSession(_ params: LocalSessionsCreateParams) async throws -> LocalSessionInfo {
        switch try await call(LocalMethod.sessionsCreate, params, as: LocalCreatedSession.self) {
        case .session(let info): return info
        case .reference(let id): return try await getSession(id).session
        }
    }

    public func getSession(_ sessionId: LocalSessionID) async throws -> LocalSessionsGetResult {
        try await call(LocalMethod.sessionsGet, LocalSessionRef(sessionId: sessionId))
    }

    /// Sends a message. Newer daemons answer with the pending item it became.
    @discardableResult
    public func send(_ params: LocalSessionsSendParams) async throws -> LocalSessionsSendResult {
        try await call(LocalMethod.sessionsSend, params, as: LocalSessionsSendResult.self)
    }

    public func interrupt(_ sessionId: LocalSessionID) async throws {
        _ = try await call(LocalMethod.sessionsInterrupt, LocalSessionRef(sessionId: sessionId), as: LocalEmpty.self)
    }

    public func archive(_ sessionId: LocalSessionID) async throws {
        _ = try await call(LocalMethod.sessionsArchive, LocalSessionRef(sessionId: sessionId), as: LocalEmpty.self)
    }

    public func updateSession(_ params: LocalSessionsUpdateParams) async throws {
        _ = try await call(LocalMethod.sessionsUpdate, params, as: LocalEmpty.self)
    }

    /// Starts or ends planning and gives the session as it is now. Throws when the daemon does
    /// not know planning: the session would go on working with its usual permissions.
    public func setPlanning(_ plan: Bool, preset: LocalPermissionPreset? = nil, for sessionId: LocalSessionID) async throws -> LocalSessionInfo {
        let session = try await call(LocalMethod.sessionsUpdate, LocalSessionsUpdateParams(sessionId: sessionId, preset: preset, plan: plan),
                                     as: LocalSessionInfo.self)
        guard session.plan == plan else { throw LocalPlanningUnsupported() }
        return session
    }

    /// Subscribes this connection, and again after every reconnect. With a session, events after
    /// `afterSeq` are replayed; later reconnects resume from the last event seen. Without one,
    /// the connection gets every session's live events.
    public func subscribe(sessionId: LocalSessionID? = nil, afterSeq: UInt64 = 0) async throws {
        let key = sessionId ?? ""
        subscriptions[key] = max(subscriptions[key] ?? 0, afterSeq)
        _ = try await call(LocalMethod.eventsSubscribe, LocalEventsSubscribeParams(sessionId: sessionId, afterSeq: afterSeq), as: LocalEmpty.self)
    }

    /// The subscriptions that will be re-sent after a reconnect ("" is the all-sessions one).
    public var activeSubscriptions: [String: UInt64] { subscriptions }

    func historyPage(_ params: LocalEventsListParams) async throws -> (value: LocalEventsListResult, bytes: Int) {
        try await measuredCall(LocalMethod.eventsList, params, as: LocalEventsListResult.self)
    }

    public func listEvents(_ params: LocalEventsListParams) async throws -> LocalEventsListResult {
        try await call(LocalMethod.eventsList, params)
    }

    @discardableResult
    public func respond(_ params: LocalApprovalsRespondParams) async throws -> LocalApprovalReply {
        try await call(LocalMethod.approvalsRespond, params, as: LocalApprovalsRespondResult.self).status
    }

    public func listTasks(_ params: LocalTasksListParams = LocalTasksListParams(includeFinished: true)) async throws -> [LocalTaskInfo] {
        try await call(LocalMethod.tasksList, params, as: LocalTasksListResult.self).tasks
    }

    /// `method.rs` names no result type; this accepts a `TaskInfo` or `{task: TaskInfo}`.
    public func getTask(_ taskId: LocalTaskID) async throws -> LocalTaskInfo {
        try await call(LocalMethod.tasksGet, LocalTaskRef(taskId: taskId), as: LocalWrappedTask.self).task
    }

    public func stopTask(_ taskId: LocalTaskID) async throws {
        _ = try await call(LocalMethod.tasksStop, LocalTaskRef(taskId: taskId), as: LocalEmpty.self)
    }

    /// Stops every task of a session. The params type is not named in `method.rs`; `SessionRef` is assumed.
    public func stopSessionTasks(_ sessionId: LocalSessionID) async throws {
        _ = try await call(LocalMethod.tasksStopSession, LocalSessionRef(sessionId: sessionId), as: LocalEmpty.self)
    }

    public func restartTask(_ taskId: LocalTaskID) async throws {
        _ = try await call(LocalMethod.tasksRestart, LocalTaskRef(taskId: taskId), as: LocalEmpty.self)
    }

    public func tail(_ params: LocalTasksTailParams) async throws -> LocalTasksTailResult {
        try await call(LocalMethod.tasksTail, params)
    }

    public func pinTask(_ taskId: LocalTaskID, pinned: Bool) async throws {
        _ = try await call(LocalMethod.tasksPin, LocalTasksPinParams(taskId: taskId, pinned: pinned), as: LocalEmpty.self)
    }

    public func listGrants() async throws -> [LocalGrant] {
        try await call(LocalMethod.grantsList, Optional<LocalEmpty>.none, as: LocalGrantsListResult.self).grants
    }

    public func revokeGrant(_ grantId: String) async throws {
        _ = try await call(LocalMethod.grantsRevoke, LocalGrantsRevokeParams(grantId: grantId), as: LocalEmpty.self)
    }

    /// Registers tools this app offers; re-sent after every reconnect.
    public func registerProvider(_ params: LocalProvidersRegisterParams) async throws {
        registeredProviders[params.provider] = params
        _ = try await call(LocalMethod.providersRegister, params, as: LocalEmpty.self)
    }
}

/// A line classified like `LocalFrame.classify`, with a notification's params decoded in the
/// same pass (`decodeNotification` reads the line a second time). `notification` is nil for
/// requests, responses and notifications with a malformed body.
struct LocalIncomingFrame: Decodable {
    let frame: LocalFrame
    let notification: LocalNotification?

    enum CodingKeys: String, CodingKey { case jsonrpc, id, method, error, params }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard try c.decode(String.self, forKey: .jsonrpc) == "2.0" else { throw LocalProtocolError.notJSONRPC }
        let id = try c.decodeIfPresent(UInt64.self, forKey: .id)
        let method = try c.decodeIfPresent(String.self, forKey: .method)
        switch (id, method) {
        case let (id?, method?):
            frame = .request(id: id, method: method)
            notification = nil
        case let (id?, nil):
            frame = .response(id: id, error: try c.decodeIfPresent(LocalRPCError.self, forKey: .error))
            notification = nil
        case let (nil, method?):
            frame = .notification(method: method)
            switch method {
            case LocalNotificationMethod.event:
                notification = (try? c.decode(LocalEvent.self, forKey: .params)).map(LocalNotification.event)
            case LocalNotificationMethod.streamDelta:
                notification = (try? c.decode(LocalStreamDelta.self, forKey: .params)).map(LocalNotification.streamDelta)
            case LocalNotificationMethod.sessionChanged:
                notification = (try? c.decode(LocalSessionInfo.self, forKey: .params)).map(LocalNotification.sessionChanged)
            case LocalNotificationMethod.taskChanged:
                notification = (try? c.decode(LocalTaskInfo.self, forKey: .params)).map(LocalNotification.taskChanged)
            case LocalNotificationMethod.inboxChanged:
                notification = (try? c.decode(LocalInboxChanged.self, forKey: .params)).map(LocalNotification.inboxChanged)
            case "schedules.changed":
                notification = (try? c.decode(LocalSchedulesList.self, forKey: .params)).map(LocalNotification.schedulesChanged)
            #if os(macOS)
            case LocalNotificationMethod.remoteChanged:
                notification = (try? c.decode(LocalRemoteStatus.self, forKey: .params)).map(LocalNotification.remoteChanged)
            #endif
            case "remote.access_changed":
                notification = (try? c.decode(RemoteSelfInfo.self, forKey: .params)).map(LocalNotification.remoteAccessChanged)
            default:
                notification = .unknown(method: method)
            }
        case (nil, nil):
            throw LocalProtocolError.notJSONRPC
        }
    }
}

/// The result of `sessions.create`, in any of the shapes the daemon may choose.
enum LocalCreatedSession: Decodable, Sendable {
    case session(LocalSessionInfo)
    case reference(LocalSessionID)

    init(from decoder: Decoder) throws {
        if let info = try? LocalSessionInfo(from: decoder) {
            self = .session(info)
        } else if let wrapped = try? LocalSessionsGetResult(from: decoder) {
            self = .session(wrapped.session)
        } else {
            self = .reference(try LocalSessionRef(from: decoder).sessionId)
        }
    }
}

/// The result of `tasks.get`: a `TaskInfo`, or one wrapped as `{task: …}`.
struct LocalWrappedTask: Decodable, Sendable {
    let task: LocalTaskInfo

    enum CodingKeys: String, CodingKey { case task }

    init(from decoder: Decoder) throws {
        if let task = try? LocalTaskInfo(from: decoder) {
            self.task = task
        } else {
            task = try decoder.container(keyedBy: CodingKeys.self).decode(LocalTaskInfo.self, forKey: .task)
        }
    }
}

/// One reply slot. `fulfill` may run before `wait`; the first result wins.
final class ReplySlot: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Data, Error>?
    private var continuation: CheckedContinuation<Data, Error>?

    func fulfill(_ result: Result<Data, Error>) {
        lock.lock()
        guard self.result == nil else { return lock.unlock() }
        self.result = result
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(with: result)
    }

    func wait() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if let result {
                lock.unlock()
                continuation.resume(with: result)
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }
}
