import CryptoKit
import Network
import XCTest
@testable import D1V

@MainActor
final class RemoteTransportTests: XCTestCase {
    private let computer = FakeComputer()
    private let device = RemoteDeviceInfo(name: "iPhone", platform: "ios", model: "iPhone 17")

    private func identity() throws -> RemoteIdentity {
        try RemoteIdentityStore(keychain: InMemoryKeychain()).identity(device: device)
    }

    private func open(_ identity: RemoteIdentity, onEnd: (@Sendable (RemoteError) -> Void)? = nil) async throws -> RemoteTransport {
        try await RemoteTransport.open(socket: computer.connect(deviceId: identity.deviceId), identity: identity,
                                       hostId: computer.hostId, hostKey: computer.publicKey, onEnd: onEnd)
    }

    func testPairingShowsTheCodeAndThenOpensASessionOnTheSameSocket() async throws {
        let identity = try identity()
        let socket = computer.connect(deviceId: identity.deviceId)
        let shown = Box<String>()
        let result = try await RemotePairing.run(socket: socket, identity: identity, hostId: computer.hostId) { shown.set($0) }
        XCTAssertEqual(result.access, .control)
        XCTAssertEqual(result.hostKey, computer.publicKey)
        XCTAssertEqual(shown.value, computer.codes.first)
        XCTAssertEqual(shown.value?.count, 6)

        let transport = try await RemoteTransport.open(socket: socket, identity: identity, hostId: computer.hostId, hostKey: result.hostKey)
        let client = LocalClient(connector: { transport }, clientName: "ios")
        await client.start()
        await remoteEventually("connected") { await client.state.isConnected }
        let me = try await client.remoteSelf()
        XCTAssertEqual(me.access, .control)
        XCTAssertTrue(computer.received.first?.contains(#""client":"ios""#) == true)
        await client.stop()
    }

    func testPairingRefusals() async throws {
        for (reason, expected) in [("declined", RemoteError.declined), ("expired", .expired)] {
            computer.refusal = reason
            let identity = try identity()
            let socket = computer.connect(deviceId: identity.deviceId)
            await assertThrows(expected) {
                _ = try await RemotePairing.run(socket: socket, identity: identity, hostId: self.computer.hostId) { _ in }
            }
            XCTAssertTrue(socket.isClosed)
        }
    }

    func testAKeyThatIsNotTheComputersIsRefused() async throws {
        let identity = try identity()
        let other = String(repeating: "0", count: 32)
        await assertThrows(.hostKeyMismatch) {
            _ = try await RemotePairing.run(socket: self.computer.connect(deviceId: identity.deviceId), identity: identity, hostId: other) { _ in }
        }
    }

    func testNotPaired() async throws {
        let identity = try identity()
        await assertThrows(.notPaired) { _ = try await self.open(identity) }
    }

    func testLargeMessagesCrossSeveralFrames() async throws {
        let identity = try identity()
        computer.allow(identity)
        let big = String(repeating: "é", count: 100_000)
        computer.answer = { method, id, _ in
            method == "big" ? #"{"jsonrpc":"2.0","id":\#(id),"result":{"text":"\#(big)"}}"# : nil
        }
        let transport = try await open(identity)
        let client = LocalClient(connector: { transport })
        await client.start()
        await remoteEventually("connected") { await client.state.isConnected }
        struct Text: Codable, Sendable { var text: String }
        let framesIn = computer.framesIn, framesOut = computer.framesOut
        let reply: Text = try await client.call("big", Text(text: big))
        XCTAssertEqual(reply.text, big)
        XCTAssertGreaterThanOrEqual(computer.framesIn - framesIn, 4)
        XCTAssertGreaterThanOrEqual(computer.framesOut - framesOut, 4)
        await client.stop()
    }

    func testSendsFromSeveralTasksKeepTheirNonces() async throws {
        let identity = try identity()
        computer.allow(identity)
        let transport = try await open(identity)
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<50 {
                group.addTask { try? await transport.send(#"{"jsonrpc":"2.0","method":"n\#(index)"}"#) }
            }
        }
        XCTAssertEqual(computer.received.count, 50)
        transport.close()
    }

    func testAMessageThatDoesNotDecryptEndsTheConnection() async throws {
        let identity = try identity()
        computer.allow(identity)
        let ended = Box<RemoteError>()
        let socket = computer.connect(deviceId: identity.deviceId)
        let transport = try await RemoteTransport.open(socket: socket, identity: identity, hostId: computer.hostId,
                                                       hostKey: computer.publicKey) { ended.set($0) }
        socket.deliver(try RemoteFrame(k: "data", n: Data(repeating: 1, count: 40).base64EncodedString()).encoded())
        do {
            for try await _ in transport.lines() {}
            XCTFail("the stream should fail")
        } catch {
            XCTAssertEqual(error as? RemoteError, .decryptionFailed)
        }
        await remoteEventually("ended") { ended.value == .decryptionFailed }
        XCTAssertTrue(socket.isClosed)
    }

    func testTheClientReconnectsAfterTheComputerComesBack() async throws {
        let identity = try identity()
        computer.allow(identity)
        let relay = FakeRelay(computer)
        let ended = Box<RemoteError>()
        let hostId = computer.hostId, key = computer.publicKey
        let client = LocalClient(connector: {
            let socket = try await relay.connect(hostId: hostId, deviceId: identity.deviceId)
            return try await RemoteTransport.open(socket: socket, identity: identity, hostId: hostId, hostKey: key) { ended.set($0) }
        }, backoff: LocalBackoff(base: .milliseconds(20), maximum: .milliseconds(100)))
        await client.start()
        await remoteEventually("connected") { await client.state.isConnected }
        computer.drop(.computerOffline) // 4410
        await remoteEventually("4410") { ended.value == .computerOffline }
        await remoteEventually("again") {
            let connected = await client.state.isConnected
            return relay.connectCount >= 2 && connected
        }
        computer.drop(.removed) // 4403
        await remoteEventually("4403") { ended.value == .removed }
        await client.stop()
    }

    // MARK: The real socket, against a local server

    func testCloseCodesAndTheTokenOverARealWebSocket() async throws {
        let parameters = NWParameters.tcp
        let options = NWProtocolWebSocket.Options()
        let header = Box<String>()
        options.setClientRequestHandler(.global()) { _, headers in
            header.set(headers.first { $0.name.lowercased() == "authorization" }?.value ?? "")
            return NWProtocolWebSocket.Response(status: .accept, subprotocol: nil)
        }
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        let port = try await serve(parameters) { connection in
            let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
            metadata.closeCode = .privateCode(4410)
            let context = NWConnection.ContentContext(identifier: "close", metadata: [metadata])
            connection.receiveMessage { _, _, _, _ in
                connection.send(content: nil, contentContext: context, isComplete: true, completion: .idempotent)
            }
        }
        let client = RemoteRelayClient(tokenBox: TokenBox("test-token"), baseURL: URL(string: "http://127.0.0.1:\(port)")!)
        let socket = try await client.connect(hostId: "h", deviceId: "d")
        try await socket.send("{}")
        await assertThrows(.computerOffline) { _ = try await socket.receive() }
        XCTAssertEqual(header.value, "Bearer test-token")
        socket.close()
    }

    func testAnHTTPRefusalBeforeTheUpgrade() async throws {
        let port = try await serve(.tcp) { connection in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                let reply = "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let client = RemoteRelayClient(tokenBox: TokenBox("t"), baseURL: URL(string: "http://127.0.0.1:\(port)")!)
        let socket = try await client.connect(hostId: "h", deviceId: "d")
        await assertThrows(.hostOffline) { _ = try await socket.receive() }
        await assertThrows(.hostOffline) { _ = try await client.hosts() }
    }

    private var listeners: [NWListener] = []

    override func tearDown() async throws {
        listeners.forEach { $0.cancel() }
        listeners = []
    }

    private func serve(_ parameters: NWParameters, handle: @escaping @Sendable (NWConnection) -> Void) async throws -> UInt16 {
        let listener = try NWListener(using: parameters, on: .any)
        listeners.append(listener)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            handle(connection)
        }
        listener.start(queue: .global())
        await remoteEventually("listening") { (listener.port?.rawValue ?? 0) != 0 }
        return try XCTUnwrap(listener.port?.rawValue)
    }

    private func assertThrows(_ expected: RemoteError, file: StaticString = #filePath, line: UInt = #line,
                              _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? RemoteError, expected, file: file, line: line)
        }
    }
}

final class Box<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T?
    var value: T? { lock.withLock { stored } }
    func set(_ new: T) { lock.withLock { stored = new } }
}
