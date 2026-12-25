import Foundation

/// The JSON of a `d` string (section 3 of the contract).
struct RemoteFrame: Codable, Equatable {
    var k: String
    var n: String?
    var code: String?
    var v: Int?
    var deviceId: String?
    var name: String?
    var platform: String?
    var model: String?
    var commit: String?
    var hostKey: String?
    var hostNonce: String?
    var deviceKey: String?
    var deviceNonce: String?
    var allowed: Bool?
    var access: String?
    var reason: String?

    enum CodingKeys: String, CodingKey {
        case k, n, code, v, name, platform, model, commit, allowed, access, reason
        case deviceId = "device_id"
        case hostKey = "host_key"
        case hostNonce = "host_nonce"
        case deviceKey = "device_key"
        case deviceNonce = "device_nonce"
    }

    func encoded() throws -> String {
        String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
    }

    static func decode(_ text: String) throws -> RemoteFrame {
        guard let frame = try? JSONDecoder().decode(RemoteFrame.self, from: Data(text.utf8)) else { throw RemoteError.protocolViolation }
        return frame
    }
}

extension RemoteSocket {
    /// The next frame, which must be of `kind`. Closes the socket after `timeout`, or when the
    /// calling task is cancelled.
    func expect(_ kind: String, timeout: Duration) async throws -> RemoteFrame {
        let expired = RemoteFlag()
        let timer = Task {
            do { try await Task.sleep(for: timeout) } catch { return }
            expired.set()
            close()
        }
        defer { timer.cancel() }
        let text: String
        do {
            text = try await withTaskCancellationHandler { try await receive() } onCancel: { close() }
        } catch {
            try Task.checkCancellation()
            if expired.isSet { throw RemoteError.timedOut }
            throw error
        }
        let frame = try RemoteFrame.decode(text)
        if frame.k == "error" { throw RemoteError.computerCode(frame.code) }
        guard frame.k == kind else { throw RemoteError.protocolViolation }
        return frame
    }
}

final class RemoteFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
    /// Reads and clears it.
    func take() -> Bool { lock.lock(); defer { lock.unlock() }; let was = value; value = false; return was }
}

/// A `LocalTransport` to a paired computer's daemon: a Noise_KK session over the relay, carrying
/// the daemon's newline-delimited JSON-RPC, so `LocalClient` works over it unchanged.
public final class RemoteTransport: LocalTransport, @unchecked Sendable {
    /// Longest plaintext of one message.
    static let chunkSize = 60_000

    private let socket: any RemoteSocket
    private let lock = NSLock()
    /// Used only inside the send chain, one message at a time.
    private var sendCipher: NoiseCipher
    private var lastSend: Task<Void, Error>?
    private var isClosed = false
    private var reader: Task<Void, Never>?
    private let stream: AsyncThrowingStream<String, Error>
    private let continuation: AsyncThrowingStream<String, Error>.Continuation
    private let onEnd: (@Sendable (RemoteError) -> Void)?

    private init(socket: any RemoteSocket, send: NoiseCipher, receive: NoiseCipher,
                 onEnd: (@Sendable (RemoteError) -> Void)?) {
        self.socket = socket
        sendCipher = send
        self.onEnd = onEnd
        (stream, continuation) = AsyncThrowingStream.makeStream(of: String.self, throwing: Error.self)
        reader = Task { [weak self, socket] in
            var cipher = receive
            var framer = LineFramer()
            do {
                while !Task.isCancelled {
                    let frame = try RemoteFrame.decode(try await socket.receive())
                    if frame.k == "error" { throw RemoteError.computerCode(frame.code) }
                    guard frame.k == "data", let data = frame.n.flatMap({ Data(base64Encoded: $0) }) else { throw RemoteError.protocolViolation }
                    guard let plaintext = try? cipher.decrypt(data) else { throw RemoteError.decryptionFailed }
                    for line in try framer.append(plaintext) { self?.continuation.yield(line) }
                }
            } catch {
                self?.finish(error as? RemoteError ?? .protocolViolation)
            }
        }
    }

    /// Runs the handshake as initiator on an open socket. `onEnd` hears why a connection that
    /// the other side or a failure ended did so (not after `close()`).
    static func open(socket: any RemoteSocket, identity: RemoteIdentity, hostId: String, hostKey: Data,
                     timeout: Duration = .seconds(15), onEnd: (@Sendable (RemoteError) -> Void)? = nil) async throws -> RemoteTransport {
        do {
            guard RemoteCrypto.id(ofPublicKey: hostKey) == hostId else { throw RemoteError.hostKeyMismatch }
            var handshake = try NoiseKKHandshake(role: .initiator, localStatic: identity.privateKey, remoteStatic: hostKey,
                                                 prologue: RemoteCrypto.prologue(hostId: hostId, deviceId: identity.deviceId))
            let first = try handshake.writeMessage()
            try await socket.send(try RemoteFrame(k: "hs", n: first.base64EncodedString()).encoded())
            let reply = try await socket.expect("hs", timeout: timeout)
            guard let data = reply.n.flatMap({ Data(base64Encoded: $0) }) else { throw RemoteError.protocolViolation }
            do { _ = try handshake.readMessage(data) } catch { throw RemoteError.badHandshake }
            let ciphers = try handshake.split()
            return RemoteTransport(socket: socket, send: ciphers.send, receive: ciphers.receive, onEnd: onEnd)
        } catch {
            socket.close()
            throw error
        }
    }

    public func send(_ line: String) async throws {
        try await enqueue(Data(line.utf8) + Data([0x0A])).value
    }

    /// Chains sends, so nonces go out in order.
    private func enqueue(_ bytes: Data) throws -> Task<Void, Error> {
        lock.lock(); defer { lock.unlock() }
        guard !isClosed else { throw LocalTransportError.closed }
        let previous = lastSend
        let task = Task { [self] in
            _ = await previous?.result
            var start = bytes.startIndex
            while start < bytes.endIndex {
                let end = bytes.index(start, offsetBy: Self.chunkSize, limitedBy: bytes.endIndex) ?? bytes.endIndex
                do {
                    let sealed = try sendCipher.encrypt(Data(bytes[start..<end]))
                    try await socket.send(try RemoteFrame(k: "data", n: sealed.base64EncodedString()).encoded())
                } catch {
                    // A lost chunk breaks the byte stream: the connection is over.
                    finish(error as? RemoteError ?? .protocolViolation)
                    throw error
                }
                start = end
            }
        }
        lastSend = task
        return task
    }

    public func lines() -> AsyncThrowingStream<String, Error> { stream }

    public func close() { finish(nil) }

    private func finish(_ error: RemoteError?) {
        lock.lock()
        let wasClosed = isClosed
        isClosed = true
        lock.unlock()
        guard !wasClosed else { return }
        reader?.cancel()
        socket.close()
        if let error {
            continuation.finish(throwing: error)
            onEnd?(error)
        } else {
            continuation.finish()
        }
    }

    deinit {
        socket.close()
    }
}

/// The pairing exchange (once per device and computer).
enum RemotePairing {
    struct Result: Sendable {
        var hostKey: Data
        var access: RemoteAccess
    }

    /// How long a request waits on the computer, plus slack.
    static let approvalTimeout: Duration = .seconds(5 * 60 + 15)

    /// Runs `pair_request` … `pair_result` on an open socket. On success the socket stays open
    /// for the session; on failure it is closed.
    static func run(socket: any RemoteSocket, identity: RemoteIdentity, hostId: String,
                    onCode: @Sendable (String) async -> Void) async throws -> Result {
        do {
            let nonce = RemoteCrypto.randomKey()
            let deviceKey = identity.publicKey
            try await socket.send(try RemoteFrame(
                k: "pair_request", v: 1, deviceId: identity.deviceId, name: String(identity.device.name.prefix(80)),
                platform: identity.device.platform, model: identity.device.model,
                commit: RemoteCrypto.commit(deviceKey: deviceKey, deviceNonce: nonce).base64EncodedString()).encoded())
            let challenge = try await socket.expect("pair_challenge", timeout: .seconds(20))
            guard let hostKey = challenge.hostKey.flatMap({ Data(base64Encoded: $0) }), hostKey.count == 32,
                  let hostNonce = challenge.hostNonce.flatMap({ Data(base64Encoded: $0) }), hostNonce.count == 32
            else { throw RemoteError.protocolViolation }
            // Before revealing anything: the key must be the one the id names.
            guard RemoteCrypto.id(ofPublicKey: hostKey) == hostId else { throw RemoteError.hostKeyMismatch }
            try await socket.send(try RemoteFrame(k: "pair_reveal", deviceKey: deviceKey.base64EncodedString(),
                                                  deviceNonce: nonce.base64EncodedString()).encoded())
            await onCode(RemoteCrypto.code(deviceKey: deviceKey, hostKey: hostKey, deviceNonce: nonce, hostNonce: hostNonce))
            let result = try await socket.expect("pair_result", timeout: approvalTimeout)
            guard result.allowed == true else { throw result.reason == "expired" ? RemoteError.expired : RemoteError.declined }
            guard let access = result.access.flatMap(RemoteAccess.init(rawValue:)) else { throw RemoteError.protocolViolation }
            return Result(hostKey: hostKey, access: access)
        } catch {
            socket.close()
            throw error
        }
    }
}
