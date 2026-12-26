import CryptoKit
import XCTest
@testable import D1V

/// The computer's end of the relay for tests: the Noise responder and the pairing exchange in
/// front of a scripted daemon.
final class FakeComputer: @unchecked Sendable {
    let key = Curve25519.KeyAgreement.PrivateKey()
    var publicKey: Data { key.publicKey.rawRepresentation }
    var hostId: String { RemoteCrypto.id(ofPublicKey: publicKey) }

    private let lock = NSLock()
    private var devices: [String: Data] = [:]
    private var sockets: [FakeSocket] = []
    var online = true
    var paused = false
    var limit: RemoteHostLimit?
    var access = RemoteAccess.control
    /// What `pair_result` says: nil allows, else the reason of the refusal.
    var refusal: String?
    var codes: [String] = []
    /// Lines of the phone, and a way to answer them; `remote.self` and `hello` are built in.
    var answer: (@Sendable (_ method: String, _ id: UInt64, _ line: String) -> String?)?
    private(set) var received: [String] = []
    /// `data` frames in each direction.
    private(set) var framesIn = 0
    private(set) var framesOut = 0

    var host: RemoteHost {
        RemoteHost(hostId: hostId, name: "Test Mac", platform: "macos", publicKey: publicKey.base64EncodedString(),
                   online: online, lastSeenAt: 0, paused: paused)
    }

    var connections: [FakeSocket] { lock.withLock { sockets.filter { !$0.isClosed } } }

    func allow(_ identity: RemoteIdentity) { lock.withLock { devices[identity.deviceId] = identity.publicKey } }
    func forget() { lock.withLock { devices = [:] } }

    func connect(deviceId: String) -> FakeSocket {
        let socket = FakeSocket()
        let session = Session(computer: self, socket: socket, deviceId: deviceId)
        socket.onSend = { session.receive($0) }
        lock.withLock { sockets.append(socket) }
        return socket
    }

    /// Ends every connection as the relay would.
    func drop(_ error: RemoteError) {
        connections.forEach { $0.fail(error) }
    }

    /// A line the daemon writes on its own.
    func push(_ line: String) {
        connections.forEach { $0.push?(line) }
    }

    private final class Session: @unchecked Sendable {
        unowned let computer: FakeComputer
        unowned let socket: FakeSocket
        let deviceId: String
        private let lock = NSLock()
        private var ciphers: (send: NoiseCipher, receive: NoiseCipher)?
        private var framer = LineFramer()
        private var commit: Data?
        private let hostNonce = RemoteCrypto.randomKey()

        init(computer: FakeComputer, socket: FakeSocket, deviceId: String) {
            self.computer = computer
            self.socket = socket
            self.deviceId = deviceId
        }

        private func reply(_ frame: RemoteFrame) {
            socket.deliver(try! frame.encoded())
        }

        private func refuse(_ code: String) {
            reply(RemoteFrame(k: "error", code: code))
            socket.fail(.removed)
        }

        func receive(_ text: String) {
            guard let frame = try? RemoteFrame.decode(text) else { return refuse("bad_handshake") }
            switch frame.k {
            case "pair_request":
                commit = frame.commit.flatMap { Data(base64Encoded: $0) }
                reply(RemoteFrame(k: "pair_challenge", hostKey: computer.publicKey.base64EncodedString(),
                                  hostNonce: hostNonce.base64EncodedString()))
            case "pair_reveal":
                guard let key = frame.deviceKey.flatMap({ Data(base64Encoded: $0) }),
                      let nonce = frame.deviceNonce.flatMap({ Data(base64Encoded: $0) }),
                      RemoteCrypto.commit(deviceKey: key, deviceNonce: nonce) == commit,
                      RemoteCrypto.id(ofPublicKey: key) == deviceId else { return refuse("bad_handshake") }
                computer.codes.append(RemoteCrypto.code(deviceKey: key, hostKey: computer.publicKey, deviceNonce: nonce,
                                                        hostNonce: hostNonce))
                if let refusal = computer.refusal {
                    reply(RemoteFrame(k: "pair_result", allowed: false, reason: refusal))
                } else {
                    computer.lock.withLock { computer.devices[deviceId] = key }
                    reply(RemoteFrame(k: "pair_result", allowed: true, access: computer.access.rawValue))
                }
            case "hs":
                guard let deviceKey = computer.lock.withLock({ computer.devices[deviceId] }) else { return refuse("not_paired") }
                do {
                    var handshake = try NoiseKKHandshake(role: .responder, localStatic: computer.key, remoteStatic: deviceKey,
                                                         prologue: RemoteCrypto.prologue(hostId: computer.hostId, deviceId: deviceId))
                    _ = try handshake.readMessage(Data(base64Encoded: frame.n ?? "") ?? Data())
                    let second = try handshake.writeMessage()
                    ciphers = try handshake.split()
                    socket.push = { [weak self] in self?.write($0) }
                    reply(RemoteFrame(k: "hs", n: second.base64EncodedString()))
                } catch {
                    refuse("bad_handshake")
                }
            case "data":
                let lines: [String] = lock.withLock {
                    guard let data = frame.n.flatMap({ Data(base64Encoded: $0) }),
                          let plaintext = try? ciphers?.receive.decrypt(data) else { return [] }
                    computer.framesIn += 1
                    return (try? framer.append(plaintext)) ?? []
                }
                lines.forEach(handle)
            default:
                refuse("bad_handshake")
            }
        }

        private func handle(_ line: String) {
            computer.lock.withLock { computer.received.append(line) }
            guard case let .request(id, method)? = try? LocalFrame.classify(Data(line.utf8)) else { return }
            if let custom = computer.answer?(method, id, line) { return write(custom) }
            switch method {
            case "hello":
                write(try! LocalFrameEncoder.response(id: id, result: LocalHelloResult(protocol: LocalProtocol.version, daemonVersion: "test", pid: 1)))
            case "remote.self":
                write(try! LocalFrameEncoder.response(id: id, result: RemoteSelfInfo(access: computer.access, name: "Test Mac", platform: "macos")))
            case "sessions.list":
                write(#"{"jsonrpc":"2.0","id":\#(id),"result":{"sessions":[]}}"#)
            case "tasks.list":
                write(#"{"jsonrpc":"2.0","id":\#(id),"result":{"tasks":[]}}"#)
            default:
                write(#"{"jsonrpc":"2.0","id":\#(id),"result":{}}"#)
            }
        }

        private func write(_ line: String) {
            lock.withLock {
                var bytes = Data((line + "\n").utf8)
                while !bytes.isEmpty {
                    let chunk = Data(bytes.prefix(RemoteTransport.chunkSize))
                    bytes = Data(bytes.dropFirst(chunk.count))
                    guard let sealed = try? ciphers?.send.encrypt(chunk) else { return }
                    computer.framesOut += 1
                    reply(RemoteFrame(k: "data", n: sealed.base64EncodedString()))
                }
            }
        }
    }
}

final class FakeSocket: RemoteSocket, @unchecked Sendable {
    private let lock = NSLock()
    private var closed = false
    private var inbox: [Result<String, RemoteError>] = []
    private var waiter: CheckedContinuation<String, Error>?
    private(set) var sent: [String] = []
    var onSend: (@Sendable (String) -> Void)?
    /// Set once a session is up.
    var push: (@Sendable (String) -> Void)?

    var isClosed: Bool { lock.withLock { closed } }

    func send(_ text: String) async throws {
        try lock.withLock {
            guard !closed else { throw RemoteError.closed }
            sent.append(text)
        }
        onSend?(text)
    }

    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if !inbox.isEmpty {
                let next = inbox.removeFirst()
                lock.unlock()
                continuation.resume(with: next.mapError { $0 as Error })
            } else if closed {
                lock.unlock()
                continuation.resume(throwing: RemoteError.closed)
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }

    private func take(_ result: Result<String, RemoteError>, closing: Bool) {
        lock.lock()
        guard !closed else { return lock.unlock() }
        if closing { closed = true }
        if let waiter {
            self.waiter = nil
            lock.unlock()
            waiter.resume(with: result.mapError { $0 as Error })
        } else {
            inbox.append(result)
            lock.unlock()
        }
    }

    func deliver(_ text: String) { take(.success(text), closing: false) }
    func fail(_ error: RemoteError) { take(.failure(error), closing: true) }
    func close() { take(.failure(.closed), closing: true) }
}

final class FakeRelay: RemoteRelaying, @unchecked Sendable {
    let computer: FakeComputer
    private let lock = NSLock()
    private(set) var calls: [String] = []
    private(set) var connectCount = 0

    init(_ computer: FakeComputer = FakeComputer()) {
        self.computer = computer
    }

    private func note(_ call: String) { lock.withLock { calls.append(call) } }

    func hosts() async throws -> RemoteHostList {
        note("hosts")
        return RemoteHostList(hosts: [computer.host], limit: computer.limit)
    }

    /// What `use` fails with.
    var useError: RemoteError?

    func use(_ hostId: String) async throws {
        note("use \(hostId)")
        if let useError { throw useError }
        computer.paused = false
    }
    func removeHost(_ hostId: String) async throws { note("removeHost") }
    func putDevice(_ deviceId: String, info: RemoteDeviceInfo) async throws { note("put \(deviceId)") }
    func deleteDevice(_ deviceId: String, token: String?) async throws { note("delete \(token ?? "-")") }

    func connect(hostId: String, deviceId: String) async throws -> any RemoteSocket {
        lock.withLock { connectCount += 1 }
        guard !computer.paused else { throw RemoteError.paused }
        guard computer.online else { throw RemoteError.hostOffline }
        return computer.connect(deviceId: deviceId)
    }
}

extension XCTestCase {
    @MainActor
    func remoteEventually(_ what: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line,
                    _ condition: () async -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("timed out: \(what)", file: file, line: line)
    }
}
