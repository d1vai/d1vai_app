import Foundation
import Observation
import SwiftTerm
import SwiftUI

#if os(iOS)
typealias PlatformFont = UIFont
typealias PlatformColor = UIColor
#else
typealias PlatformFont = NSFont
typealias PlatformColor = NSColor
#endif

/// One shell session: the terminal emulator view, its connection and its lifecycle.
@MainActor
@Observable
final class TerminalSession: Identifiable, @preconcurrency TerminalViewDelegate {
    enum Phase: Equatable {
        /// Asking the server for a session.
        case starting
        case connecting
        case ready
        case reconnecting(attempt: Int)
        /// The shell process ended.
        case exited(code: Int?, signal: String?)
        case failed(message: String, canRetry: Bool)
        /// This month's cloud workspace hours are used up (business code 40302).
        case quotaExhausted
        /// Closed by the user.
        case ended
    }

    nonisolated let id = UUID()
    let target: ShellTarget
    private(set) var phase: Phase = .starting
    private(set) var cwd = ""
    private(set) var windowTitle = ""
    /// True while the sticky Ctrl key of the iOS key bar is armed.
    var controlArmed = false

    /// The emulator. Owned here so switching between sessions keeps the scrollback.
    @ObservationIgnored let view: TerminalView
    @ObservationIgnored private let service: ShellSessionService
    @ObservationIgnored private let isDemo: Bool
    @ObservationIgnored private let policy = TerminalReconnectPolicy()
    @ObservationIgnored private var channel: TerminalChannel?
    @ObservationIgnored private var connection: ShellConnection?
    @ObservationIgnored private var ticketUsed = false
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var resizeDebounce: Task<Void, Never>?
    @ObservationIgnored private var controlObserver: NSObjectProtocol?

    init(target: ShellTarget, service: ShellSessionService, isDemo: Bool, fontSize: CGFloat) {
        self.target = target
        self.service = service
        self.isDemo = isDemo
        view = TerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        view.font = TerminalSession.font(size: fontSize)
        view.terminalDelegate = self
        #if os(iOS)
        view.inputAccessoryView = nil
        controlObserver = NotificationCenter.default.addObserver(forName: Notification.Name("SwiftTerm.TerminalView.controlModifierReset"), object: view, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.controlArmed = false }
        }
        #endif
    }

    deinit {
        if let controlObserver { NotificationCenter.default.removeObserver(controlObserver) }
    }

    static func font(size: CGFloat) -> PlatformFont {
        PlatformFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    var isLive: Bool {
        switch phase {
        case .starting, .connecting, .ready, .reconnecting: return true
        default: return false
        }
    }

    var acceptsInput: Bool { phase == .ready }

    // MARK: - Lifecycle

    func start() {
        work?.cancel()
        phase = .starting
        attempt = 0
        let size = currentSize
        work = Task { [weak self, service, target] in
            do {
                let connection = try await service.create(target: target, columns: size.columns, rows: size.rows)
                guard let self, !Task.isCancelled else { return }
                self.connection = connection
                self.ticketUsed = false
                self.cwd = connection.cwd
                self.connect()
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.handleRequestError(error.asAPIError, canRetry: true)
            }
        }
    }

    /// Reconnects after a failure, or starts over when there is no session to return to.
    func retry() {
        guard !isLive else { return }
        attempt = 0
        if connection != nil, phase != .quotaExhausted {
            reconnect(after: 0, refreshTicket: true)
        } else {
            start()
        }
    }

    /// Called when the app returns to the foreground: sockets rarely survive a suspension.
    func resumeIfNeeded() {
        if case .failed(_, true) = phase, connection != nil { retry() }
    }

    /// Closes the shell on the server and stops the session.
    func end() {
        work?.cancel()
        channel?.close(detach: false)
        channel = nil
        if let sessionId = connection?.sessionId, phase != .ended, !isExited {
            let service = service
            Task.detached { try? await service.close(sessionId: sessionId) }
        }
        connection = nil
        phase = .ended
    }

    private var isExited: Bool {
        if case .exited = phase { return true }
        return false
    }

    // MARK: - Input

    func send(_ bytes: [UInt8]) {
        guard acceptsInput else { return }
        channel?.sendInput(Data(bytes))
    }

    func send(text: String) {
        send(Array(text.utf8))
    }

    /// Ctrl-C as a signal, so it works even when the foreground program ignores the key.
    func interrupt() {
        guard acceptsInput else { return }
        channel?.signal(.interrupt)
        channel?.sendInput(Data([0x03]))
    }

    /// Clears the screen and scrollback, then asks the shell to redraw its prompt.
    func clear() {
        view.feed(text: "\u{1B}[3J\u{1B}[2J\u{1B}[H")
        send([0x0C])
    }

    func setFontSize(_ size: CGFloat) {
        view.font = TerminalSession.font(size: size)
    }

    func applyTheme(dark: Bool) {
        let background = dark ? PlatformColor(red: 0.07, green: 0.07, blue: 0.08, alpha: 1) : PlatformColor(red: 1, green: 1, blue: 1, alpha: 1)
        let foreground = dark ? PlatformColor(red: 0.92, green: 0.92, blue: 0.94, alpha: 1) : PlatformColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1)
        view.nativeBackgroundColor = background
        view.nativeForegroundColor = foreground
        view.caretColor = PlatformColor(Color.accentColor)
        #if os(iOS)
        view.keyboardAppearance = dark ? .dark : .light
        #endif
    }

    private var currentSize: (columns: Int, rows: Int) {
        let terminal = view.getTerminal()
        return (min(max(terminal.cols, 20), TerminalProtocol.maxColumns), min(max(terminal.rows, 5), TerminalProtocol.maxRows))
    }

    // MARK: - Connection

    private func connect() {
        guard let connection else { return }
        channel?.close(detach: false)
        let size = currentSize
        if case .reconnecting = phase {} else { phase = .connecting }

        #if DEBUG
        if isDemo {
            let demo = DemoTerminalChannel(sessionId: connection.sessionId, cwd: connection.cwd, target: target)
            demo.onEvent = { [weak self] in self?.handle($0) }
            channel = demo
            demo.start()
            return
        }
        #endif

        do {
            let url = try TerminalProtocol.webSocketURL(base: connection.websocketURL, ticket: connection.connectionTicket)
            let transport = TerminalTransport()
            transport.onEvent = { [weak self, weak transport] event in
                guard let self, let transport, self.channel === transport else { return }
                self.handle(event)
            }
            channel = transport
            ticketUsed = true
            transport.connect(url: url, columns: size.columns, rows: size.rows)
        } catch {
            phase = .failed(message: TerminalSession.message(for: "websocket_url_not_allowed"), canRetry: false)
        }
    }

    private func handle(_ event: TerminalTransportEvent) {
        switch event {
        case .output(let data):
            view.feed(byteArray: ArraySlice(data))
        case .control(let control):
            switch control {
            case .ready(let sessionId, let path):
                guard sessionId == connection?.sessionId else {
                    channel?.close(detach: false)
                    channel = nil
                    phase = .failed(message: TerminalSession.message(for: TerminalFailure.sessionMismatch.code), canRetry: false)
                    return
                }
                attempt = 0
                cwd = path
                phase = .ready
                let size = currentSize
                channel?.resize(columns: size.columns, rows: size.rows)
            case .cwd(let path):
                cwd = path
            case .exit(let code, let signal):
                channel?.close(detach: false)
                channel = nil
                phase = .exited(code: code, signal: signal)
            case .error(let code, let retryable):
                channel?.close(detach: false)
                channel = nil
                handleFailure(TerminalFailure(code, retryable: retryable))
            case .pong:
                break
            }
        case .failure(let failure):
            channel = nil
            handleFailure(failure)
        }
    }

    private func handleFailure(_ failure: TerminalFailure) {
        guard phase != .ended else { return }
        let decision = policy.decide(failure: failure, attempt: attempt, ticketUsed: ticketUsed, ticketExpiresAt: connection?.ticketExpiresAt)
        switch decision {
        case .reconnect(let delay, let refreshTicket):
            reconnect(after: delay, refreshTicket: refreshTicket)
        case .giveUp:
            phase = .failed(message: TerminalSession.message(for: failure.code), canRetry: connection != nil)
        }
    }

    private func reconnect(after delay: TimeInterval, refreshTicket: Bool) {
        guard let sessionId = connection?.sessionId else { return }
        attempt += 1
        phase = .reconnecting(attempt: attempt)
        work?.cancel()
        work = Task { [weak self, service] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            do {
                if refreshTicket {
                    let fresh = try await service.refreshTicket(sessionId: sessionId)
                    guard let self, !Task.isCancelled else { return }
                    self.connection = fresh
                    self.ticketUsed = false
                }
                guard let self, !Task.isCancelled else { return }
                self.connect()
            } catch {
                guard let self, !Task.isCancelled else { return }
                let apiError = error.asAPIError
                if case .transport = apiError {
                    self.handleFailure(TerminalFailure("ticket_refresh_failed", retryable: true))
                } else {
                    self.handleRequestError(apiError, canRetry: false)
                }
            }
        }
    }

    private func handleRequestError(_ error: APIError, canRetry: Bool) {
        switch error {
        case .workspaceHoursExhausted:
            phase = .quotaExhausted
        case .cancelled:
            break
        default:
            // The session is gone on the server: retrying would only fail again, so start a new one.
            if !canRetry { connection = nil }
            phase = .failed(message: error.userMessage, canRetry: true)
        }
    }

    /// Readable text for the failure codes of the transport and the server.
    static func message(for code: String) -> String {
        switch code {
        case "websocket_connect_failed", "websocket_closed", "websocket_error", "ticket_refresh_failed":
            return String(localized: "The connection to your workspace was lost.")
        case "terminal_heartbeat_timeout":
            return String(localized: "Your workspace stopped responding.")
        case "websocket_url_not_allowed", "websocket_subprotocol_mismatch", "terminal_protocol_error", "terminal_session_mismatch":
            return String(localized: "The terminal couldn't establish a secure connection. Update the app and try again.")
        default:
            return String(localized: "The terminal session ended unexpectedly (\(code)).")
        }
    }

    // MARK: - TerminalViewDelegate

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        resizeDebounce?.cancel()
        resizeDebounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard let self, !Task.isCancelled, newCols > 0, newRows > 0 else { return }
            self.channel?.resize(columns: min(newCols, TerminalProtocol.maxColumns), rows: min(newRows, TerminalProtocol.maxRows))
        }
    }

    func setTerminalTitle(source: TerminalView, title: String) {
        windowTitle = title
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        guard let directory, !directory.isEmpty else { return }
        cwd = URL(string: directory)?.path ?? directory
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        guard acceptsInput else { return }
        channel?.sendInput(Data(data))
    }

    func scrolled(source: TerminalView, position: Double) {}

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        openLink(link)
    }

    private func openLink(_ link: String) {
        guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        #if os(iOS)
        UIApplication.shared.open(url)
        #else
        NSWorkspace.shared.open(url)
        #endif
    }

    func bell(source: TerminalView) {}

    func clipboardCopy(source: TerminalView, content: Data) {
        guard let text = String(data: content, encoding: .utf8) else { return }
        PlatformPasteboard.copy(text)
    }

    func clipboardRead(source: TerminalView) -> Data? { nil }

    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}

    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

/// Plain-text clipboard access on both platforms.
enum PlatformPasteboard {
    static func copy(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }

    static var string: String? {
        #if os(iOS)
        UIPasteboard.general.string
        #else
        NSPasteboard.general.string(forType: .string)
        #endif
    }
}
