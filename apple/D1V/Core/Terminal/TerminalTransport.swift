import Foundation

/// What a terminal connection reports to its owner. Delivered on the main actor.
public enum TerminalTransportEvent: Sendable {
    case output(Data)
    case control(TerminalServerControl)
    /// The connection is over and will not deliver anything else.
    case failure(TerminalFailure)
}

/// The byte pipe behind a terminal view: the live WebSocket, or the local demo shell.
@MainActor
public protocol TerminalChannel: AnyObject {
    var onEvent: ((TerminalTransportEvent) -> Void)? { get set }
    var isReady: Bool { get }
    func sendInput(_ data: Data)
    func resize(columns: Int, rows: Int)
    func signal(_ signal: TerminalProtocol.Signal)
    /// Ends the connection. With `detach` the shell keeps running on the server.
    func close(detach: Bool)
}

/// One WebSocket connection speaking `d1v-terminal.v1`. Single use: make a new one to reconnect.
@MainActor
public final class TerminalTransport: NSObject, TerminalChannel {
    public var onEvent: ((TerminalTransportEvent) -> Void)?
    public private(set) var isReady = false

    private let heartbeatInterval: Duration
    private let heartbeatTimeout: Duration
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var receiveLoop: Task<Void, Never>?
    private var heartbeat: Task<Void, Never>?
    private var expectedPong: Int?
    private var closed = false
    private var opened = false
    private var size: (columns: Int, rows: Int) = (80, 24)

    public init(heartbeatInterval: Duration = .seconds(20), heartbeatTimeout: Duration = .seconds(10)) {
        self.heartbeatInterval = heartbeatInterval
        self.heartbeatTimeout = heartbeatTimeout
    }

    /// Opens the socket and sends `open`. `ready` arrives later as a control event.
    public func connect(url: URL, columns: Int, rows: Int) {
        guard task == nil, !closed else { return }
        size = (columns, rows)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: configuration, delegate: SocketDelegate(owner: self), delegateQueue: nil)
        var request = URLRequest(url: url)
        request.setValue(TerminalProtocol.subprotocol, forHTTPHeaderField: "Sec-WebSocket-Protocol")
        request.setValue(APIClient.clientName, forHTTPHeaderField: "User-Agent")
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = 1 << 20
        self.session = session
        self.task = task
        task.resume()
        receiveLoop = Task { [weak self] in await self?.receive(from: task) }
    }

    public func sendInput(_ data: Data) {
        guard isReady, let task else { return }
        for frame in TerminalProtocol.encodeInputFrames(data) {
            task.send(.data(frame)) { _ in }
        }
    }

    public func resize(columns: Int, rows: Int) {
        size = (columns, rows)
        guard isReady, let frame = try? TerminalProtocol.encodeResize(columns: columns, rows: rows) else { return }
        sendText(frame)
    }

    public func signal(_ signal: TerminalProtocol.Signal) {
        guard isReady else { return }
        sendText(TerminalProtocol.encodeSignal(signal))
    }

    public func close(detach: Bool) {
        guard !closed else { return }
        closed = true
        if detach, opened { sendText(TerminalProtocol.encodeDetach()) }
        tearDown(reason: detach ? "terminal_detached" : "terminal_closed")
    }

    // MARK: - Socket events

    fileprivate func socketDidOpen(negotiated: String?) {
        guard !closed else { return }
        guard negotiated == TerminalProtocol.subprotocol else {
            fail(.subprotocolMismatch)
            return
        }
        opened = true
        if let frame = try? TerminalProtocol.encodeOpen(columns: size.columns, rows: size.rows) {
            sendText(frame)
        } else {
            fail(.protocolError)
        }
    }

    private func receive(from task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                guard !closed else { return }
                switch message {
                case .data(let data): handleBinary(data)
                case .string(let text): handleText(text)
                @unknown default: break
                }
            } catch {
                guard !closed, !Task.isCancelled else { return }
                fail(opened ? .socketClosed : .connectFailed)
                return
            }
        }
    }

    private func handleBinary(_ frame: Data) {
        do {
            onEvent?(.output(try TerminalProtocol.decodeOutput(frame)))
        } catch {
            fail(.protocolError)
        }
    }

    private func handleText(_ frame: String) {
        let control: TerminalServerControl
        do {
            control = try TerminalProtocol.decodeControl(frame)
        } catch {
            fail(.protocolError)
            return
        }
        switch control {
        case .ready:
            isReady = true
            startHeartbeat()
        case .pong(let timestamp):
            if timestamp == expectedPong { expectedPong = nil }
            return
        case .exit, .error:
            isReady = false
            heartbeat?.cancel()
        case .cwd:
            break
        }
        onEvent?(.control(control))
    }

    // MARK: - Heartbeat

    private func startHeartbeat() {
        heartbeat?.cancel()
        heartbeat = Task { [weak self, heartbeatInterval, heartbeatTimeout] in
            while !Task.isCancelled {
                guard let self, self.isReady else { return }
                let timestamp = Int(Date().timeIntervalSince1970 * 1000)
                self.expectedPong = timestamp
                self.sendText(TerminalProtocol.encodePing(timestamp: timestamp))
                let deadline = ContinuousClock.now + heartbeatTimeout
                while self.expectedPong != nil, ContinuousClock.now < deadline, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                if Task.isCancelled { return }
                if self.expectedPong != nil {
                    self.fail(.heartbeatTimeout)
                    return
                }
                try? await Task.sleep(for: heartbeatInterval)
            }
        }
    }

    // MARK: - Helpers

    private func sendText(_ text: String) {
        task?.send(.string(text)) { _ in }
    }

    private func fail(_ failure: TerminalFailure) {
        guard !closed else { return }
        closed = true
        tearDown(reason: failure.code)
        onEvent?(.failure(failure))
    }

    private func tearDown(reason: String) {
        isReady = false
        heartbeat?.cancel()
        receiveLoop?.cancel()
        task?.cancel(with: .normalClosure, reason: Data(reason.utf8))
        session?.finishTasksAndInvalidate()
        task = nil
        session = nil
    }

    /// `URLSession` keeps its delegate alive and calls it off the main thread, so it is a separate object.
    private final class SocketDelegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
        weak var owner: TerminalTransport?

        init(owner: TerminalTransport) {
            self.owner = owner
        }

        func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
            Task { @MainActor [weak owner] in owner?.socketDidOpen(negotiated: `protocol`) }
        }
    }
}
