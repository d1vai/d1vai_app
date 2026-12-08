import XCTest
@testable import D1V

final class TerminalProtocolTests: XCTestCase {
    // MARK: - Binary frames

    func testInputFrameIsPrefixedWithInputChannel() throws {
        let frame = try TerminalProtocol.encodeInput(Data("ls\r".utf8))
        XCTAssertEqual(Array(frame), [0x00, 0x6C, 0x73, 0x0D])
    }

    func testInputFrameRejectsOversizedPayload() {
        let payload = Data(count: TerminalProtocol.maxBinaryPayloadBytes + 1)
        XCTAssertThrowsError(try TerminalProtocol.encodeInput(payload)) {
            XCTAssertEqual($0 as? TerminalProtocolError, .binaryFrameTooLarge)
        }
    }

    func testLargeInputIsSplitIntoFramesOfAtMost64KB() {
        let payload = Data((0..<(150 * 1024)).map { UInt8($0 % 251) })
        let frames = TerminalProtocol.encodeInputFrames(payload)
        XCTAssertEqual(frames.count, 3)
        XCTAssertTrue(frames.allSatisfy { $0.first == TerminalProtocol.inputChannel && $0.count <= TerminalProtocol.maxBinaryPayloadBytes + 1 })
        XCTAssertEqual(frames.reduce(Data()) { $0 + $1.dropFirst() }, payload)
        XCTAssertTrue(TerminalProtocol.encodeInputFrames(Data()).isEmpty)
    }

    func testOutputFrameDecoding() throws {
        XCTAssertEqual(try TerminalProtocol.decodeOutput(Data([0x01, 0x68, 0x69])), Data("hi".utf8))
        XCTAssertEqual(try TerminalProtocol.decodeOutput(Data([0x01])), Data())
        XCTAssertThrowsError(try TerminalProtocol.decodeOutput(Data())) {
            XCTAssertEqual($0 as? TerminalProtocolError, .emptyBinaryFrame)
        }
        XCTAssertThrowsError(try TerminalProtocol.decodeOutput(Data([0x00, 0x68]))) {
            XCTAssertEqual($0 as? TerminalProtocolError, .binaryChannelNotAllowed)
        }
        XCTAssertThrowsError(try TerminalProtocol.decodeOutput(Data([0x01]) + Data(count: TerminalProtocol.maxBinaryPayloadBytes + 1))) {
            XCTAssertEqual($0 as? TerminalProtocolError, .binaryFrameTooLarge)
        }
    }

    // MARK: - Client control frames

    private func object(_ frame: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(frame.utf8)) as? [String: Any])
    }

    func testOpenFrame() throws {
        let frame = try object(TerminalProtocol.encodeOpen(columns: 120, rows: 40))
        XCTAssertEqual(frame["type"] as? String, "open")
        XCTAssertEqual(frame["version"] as? Int, 1)
        XCTAssertEqual(frame["cols"] as? Int, 120)
        XCTAssertEqual(frame["rows"] as? Int, 40)
        XCTAssertEqual(frame["term"] as? String, "xterm-256color")
    }

    func testResizePingSignalDetachFrames() throws {
        XCTAssertEqual(try TerminalProtocol.encodeResize(columns: 80, rows: 24), #"{"type":"resize","cols":80,"rows":24}"#)
        XCTAssertEqual(TerminalProtocol.encodePing(timestamp: 1_765_000_000_123), #"{"type":"ping","timestamp":1765000000123}"#)
        XCTAssertEqual(TerminalProtocol.encodeSignal(.interrupt), #"{"type":"signal","signal":"SIGINT"}"#)
        XCTAssertEqual(TerminalProtocol.encodeSignal(.hangup), #"{"type":"signal","signal":"SIGHUP"}"#)
        XCTAssertEqual(TerminalProtocol.encodeDetach(), #"{"type":"detach"}"#)
    }

    func testInvalidSizesAreRejected() {
        for (columns, rows) in [(0, 24), (80, 0), (1001, 24), (80, 501), (-1, -1)] {
            XCTAssertThrowsError(try TerminalProtocol.encodeOpen(columns: columns, rows: rows)) {
                XCTAssertEqual($0 as? TerminalProtocolError, .invalidTerminalSize)
            }
            XCTAssertThrowsError(try TerminalProtocol.encodeResize(columns: columns, rows: rows))
        }
        XCTAssertNoThrow(try TerminalProtocol.encodeResize(columns: 1000, rows: 500))
    }

    // MARK: - Server control frames

    func testServerControlDecoding() throws {
        XCTAssertEqual(try TerminalProtocol.decodeControl(#"{"type":"ready","session_id":"s1","cwd":"/workspace"}"#), .ready(sessionId: "s1", cwd: "/workspace"))
        XCTAssertEqual(try TerminalProtocol.decodeControl(#"{"type":"pong","timestamp":42}"#), .pong(timestamp: 42))
        XCTAssertEqual(try TerminalProtocol.decodeControl(#"{"type":"cwd","path":"/workspace/app"}"#), .cwd(path: "/workspace/app"))
        XCTAssertEqual(try TerminalProtocol.decodeControl(#"{"type":"exit","code":0,"signal":null}"#), .exit(code: 0, signal: nil))
        XCTAssertEqual(try TerminalProtocol.decodeControl(#"{"type":"exit","code":null,"signal":"SIGKILL"}"#), .exit(code: nil, signal: "SIGKILL"))
        XCTAssertEqual(try TerminalProtocol.decodeControl(#"{"type":"exit"}"#), .exit(code: nil, signal: nil))
        XCTAssertEqual(try TerminalProtocol.decodeControl(#"{"type":"error","code":"node_unavailable","retryable":true}"#), .error(code: "node_unavailable", retryable: true))
        XCTAssertEqual(try TerminalProtocol.decodeControl(#"{"type":"error","code":"session_closed","retryable":false}"#), .error(code: "session_closed", retryable: false))
    }

    func testMalformedControlFramesAreRejected() {
        let cases: [(String, TerminalProtocolError)] = [
            ("not json", .invalidControlJSON),
            ("[1,2]", .invalidControlShape),
            (#"{"type":"hello"}"#, .unsupportedControlType),
            (#"{"cwd":"/"}"#, .unsupportedControlType),
            (#"{"type":"ready","session_id":"","cwd":"/"}"#, .invalidControlShape),
            (#"{"type":"ready","session_id":"s1"}"#, .invalidControlShape),
            (#"{"type":"pong","timestamp":"42"}"#, .invalidControlShape),
            (#"{"type":"pong","timestamp":1.5}"#, .invalidControlShape),
            (#"{"type":"pong","timestamp":true}"#, .invalidControlShape),
            (#"{"type":"exit","code":"0"}"#, .invalidControlShape),
            (#"{"type":"error","code":"x","retryable":1}"#, .invalidControlShape),
            (#"{"type":"error","code":"x"}"#, .invalidControlShape),
        ]
        for (frame, expected) in cases {
            XCTAssertThrowsError(try TerminalProtocol.decodeControl(frame), frame) {
                XCTAssertEqual($0 as? TerminalProtocolError, expected, frame)
            }
        }
        let oversized = #"{"type":"cwd","path":""# + String(repeating: "a", count: TerminalProtocol.maxControlFrameBytes) + #""}"#
        XCTAssertThrowsError(try TerminalProtocol.decodeControl(oversized)) {
            XCTAssertEqual($0 as? TerminalProtocolError, .controlFrameTooLarge)
        }
    }

    // MARK: - WebSocket URL

    func testWebSocketURLAddsTicketAndKeepsQuery() throws {
        let url = try TerminalProtocol.webSocketURL(base: URL(string: "wss://node-1.d1v.ai/terminal/ws?session=s1&ticket=old")!, ticket: "t+/=1")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(url.scheme, "wss")
        XCTAssertEqual(items.first { $0.name == "session" }?.value, "s1")
        XCTAssertEqual(items.filter { $0.name == "ticket" }.map(\.value), ["t+/=1"])
    }

    func testWebSocketURLOnlyAllowsSecureSchemes() {
        for raw in ["ws://node-1.d1v.ai/ws", "https://node-1.d1v.ai/ws", "wss://user:pass@node-1.d1v.ai/ws", "wss://node-1.d1v.ai/ws#frag", "ws://localhost:8080/ws"] {
            XCTAssertThrowsError(try TerminalProtocol.webSocketURL(base: URL(string: raw)!, ticket: "t"), raw) {
                XCTAssertEqual($0 as? TerminalProtocolError, .webSocketURLNotAllowed)
            }
        }
        XCTAssertNoThrow(try TerminalProtocol.webSocketURL(base: URL(string: "ws://localhost:8080/ws")!, ticket: "t", allowInsecureLocalhost: true))
        XCTAssertThrowsError(try TerminalProtocol.webSocketURL(base: URL(string: "ws://example.com/ws")!, ticket: "t", allowInsecureLocalhost: true))
    }

    func testTicketRedaction() {
        XCTAssertEqual(TerminalProtocol.redactTicket("wss://n.d1v.ai/ws?session=1&ticket=secret&x=2"), "wss://n.d1v.ai/ws?session=1&ticket=[redacted]&x=2")
        XCTAssertEqual(TerminalProtocol.redactTicket("failed: wss://n.d1v.ai/ws?TICKET=abc closed"), "failed: wss://n.d1v.ai/ws?TICKET=[redacted] closed")
        XCTAssertEqual(TerminalProtocol.redactTicket("no secrets here"), "no secrets here")
    }

    // MARK: - Reconnect policy

    func testNonRetryableFailuresGiveUp() {
        let policy = TerminalReconnectPolicy()
        for failure in [TerminalFailure.protocolError, .subprotocolMismatch, .sessionMismatch, TerminalFailure("session_closed", retryable: false)] {
            XCTAssertEqual(policy.decide(failure: failure, attempt: 0, ticketUsed: true, ticketExpiresAt: Date().addingTimeInterval(60)), .giveUp)
        }
    }

    func testRetryableFailuresBackOffExponentiallyUpToTheCap() {
        let policy = TerminalReconnectPolicy(maxAttempts: 6, baseDelay: 1, maxDelay: 10)
        let delays = (0..<6).map { attempt -> TimeInterval? in
            if case .reconnect(let delay, _) = policy.decide(failure: .socketClosed, attempt: attempt, ticketUsed: true, ticketExpiresAt: nil) { return delay }
            return nil
        }
        XCTAssertEqual(delays, [1, 2, 4, 8, 10, 10])
        XCTAssertEqual(policy.decide(failure: .socketClosed, attempt: 6, ticketUsed: true, ticketExpiresAt: nil), .giveUp)
    }

    func testTicketIsRefreshedWhenUsedOrAboutToExpire() {
        let policy = TerminalReconnectPolicy(baseDelay: 1, ticketLeeway: 5)
        let now = Date(timeIntervalSince1970: 1_000_000)
        // A used ticket is single-use: always refresh.
        XCTAssertEqual(policy.decide(failure: .heartbeatTimeout, attempt: 0, ticketUsed: true, ticketExpiresAt: now.addingTimeInterval(300), now: now),
                       .reconnect(after: 1, refreshTicket: true))
        // Unused and still valid after the delay: reuse.
        XCTAssertEqual(policy.decide(failure: .connectFailed, attempt: 0, ticketUsed: false, ticketExpiresAt: now.addingTimeInterval(300), now: now),
                       .reconnect(after: 1, refreshTicket: false))
        // Unused but expired by the time the reconnect happens.
        XCTAssertEqual(policy.decide(failure: .connectFailed, attempt: 2, ticketUsed: false, ticketExpiresAt: now.addingTimeInterval(8), now: now),
                       .reconnect(after: 4, refreshTicket: true))
        XCTAssertEqual(policy.decide(failure: .connectFailed, attempt: 0, ticketUsed: false, ticketExpiresAt: nil, now: now),
                       .reconnect(after: 1, refreshTicket: true))
        XCTAssertTrue(policy.isTicketExpired(now.addingTimeInterval(5), now: now))
        XCTAssertFalse(policy.isTicketExpired(now.addingTimeInterval(6), now: now))
    }

    // MARK: - Session payloads

    func testShellConnectionDecoding() throws {
        let json = #"{"code":0,"msg":"success","data":{"session_id":"sh_1","workspace_scope":"project","project_id":"p1","runtime_provider":"k8s","node_id":"n1","cwd":"/workspace/p1","transport":"relay","websocket_url":"wss://relay.d1v.ai/ws","connection_ticket":"tk","ticket_expires_at":"2026-12-09T10:00:30Z"}}"#
        let connection = try Envelope.decode(ShellConnection.self, from: Data(json.utf8))
        XCTAssertEqual(connection.sessionId, "sh_1")
        XCTAssertEqual(connection.projectId, "p1")
        XCTAssertEqual(connection.transport, "relay")
        XCTAssertEqual(connection.websocketURL.host, "relay.d1v.ai")
        XCTAssertEqual(connection.ticketExpiresAt, ISO8601DateFormatter().date(from: "2026-12-09T10:00:30Z"))
    }

    func testShellConnectionRequiresTicketAndURL() {
        let missingTicket = #"{"code":0,"msg":"success","data":{"session_id":"s","cwd":"/","websocket_url":"wss://x.d1v.ai/ws","connection_ticket":""}}"#
        XCTAssertThrowsError(try Envelope.decode(ShellConnection.self, from: Data(missingTicket.utf8)))
        let badURL = #"{"code":0,"msg":"success","data":{"session_id":"s","cwd":"/","websocket_url":"not a url","connection_ticket":"t"}}"#
        XCTAssertThrowsError(try Envelope.decode(ShellConnection.self, from: Data(badURL.utf8)))
    }

    func testWorkspaceHoursErrorMapsToPlanLimit() {
        let json = #"{"code":40302,"msg":"Cloud workspace hours exhausted","data":null}"#
        XCTAssertThrowsError(try Envelope.decode(ShellConnection.self, from: Data(json.utf8))) { error in
            guard case .workspaceHoursExhausted = error as? APIError else { return XCTFail("\(error)") }
        }
    }
}
