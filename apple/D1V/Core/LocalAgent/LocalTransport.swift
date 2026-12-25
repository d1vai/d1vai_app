import Foundation
#if os(macOS)
import Darwin
#endif

/// One connection to the daemon that carries newline-delimited JSON-RPC frames.
///
/// The live implementation is a Unix domain socket (`UnixSocketTransport`); demo mode and tests
/// use `ScriptedLocalTransport`. A transport is used for one connection only: `LocalClient`
/// asks its connector for a new one after a disconnect.
public protocol LocalTransport: AnyObject, Sendable {
    /// Writes one frame. `line` must not contain a newline; the transport adds it.
    func send(_ line: String) async throws
    /// Frames from the other side, without the newline. Finishes when the connection closes
    /// and throws when it fails. Only one consumer may iterate it.
    func lines() -> AsyncThrowingStream<String, Error>
    /// Closes the connection. `lines()` finishes afterwards.
    func close()
}

/// Failures of a transport.
public enum LocalTransportError: Error, Equatable, Sendable {
    /// The socket path does not fit in `sockaddr_un` (104 bytes on macOS).
    case pathTooLong(String)
    /// `socket`, `connect`, `read` or `write` failed with this `errno`.
    case system(call: String, code: Int32)
    case closed
    /// A frame grew past `LineFramer.maxLineBytes` without a newline.
    case frameTooLarge
}

// MARK: - Framing

/// Splits a byte stream into lines. Keeps the bytes of an unfinished line until the rest
/// arrives, so it handles a frame split over several reads and several frames in one read.
public struct LineFramer: Sendable {
    /// Largest frame accepted. A tool result can carry a large diff, so this is generous.
    public static let maxLineBytes = 32 * 1024 * 1024

    private var buffer = Data()
    private let maxLineBytes: Int

    public init(maxLineBytes: Int = LineFramer.maxLineBytes) {
        self.maxLineBytes = maxLineBytes
    }

    /// Bytes waiting for their newline.
    public var pendingByteCount: Int { buffer.count }

    /// Adds bytes and returns the lines they complete. Empty lines are skipped and a trailing
    /// carriage return is dropped.
    public mutating func append(_ data: Data) throws -> [String] {
        buffer.append(data)
        var lines: [String] = []
        var start = buffer.startIndex
        while let newline = buffer[start...].firstIndex(of: 0x0A) {
            var end = newline
            if end > start, buffer[end - 1] == 0x0D { end -= 1 }
            if end > start {
                lines.append(String(decoding: buffer[start..<end], as: UTF8.self))
            }
            start = newline + 1
        }
        buffer = Data(buffer[start...])
        if buffer.count > maxLineBytes {
            buffer = Data()
            throw LocalTransportError.frameTooLarge
        }
        return lines
    }
}

// MARK: - Unix socket

#if os(macOS)

/// A connection over a Unix domain socket, with POSIX calls: Network.framework's Unix endpoints
/// add nothing here and are harder to drive from tests.
///
/// Reads run on a dispatch read source; writes are serialized on their own queue and loop until
/// every byte is written.
public final class UnixSocketTransport: LocalTransport, @unchecked Sendable {
    private let fd: Int32
    private let readQueue = DispatchQueue(label: "ai.d1v.local.socket.read")
    private let writeQueue = DispatchQueue(label: "ai.d1v.local.socket.write")
    private let lock = NSLock()
    private var source: DispatchSourceRead?
    private var isClosed = false
    private let stream: AsyncThrowingStream<String, Error>
    private let continuation: AsyncThrowingStream<String, Error>.Continuation

    private init(fd: Int32) {
        self.fd = fd
        (stream, continuation) = AsyncThrowingStream.makeStream(of: String.self, throwing: Error.self)
        startReading()
    }

    /// Connects to the socket at `path`. Runs the blocking `connect` off the caller's thread.
    public static func connect(path: String) async throws -> UnixSocketTransport {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: UnixSocketTransport(fd: try openSocket(path: path)))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// True when something accepts connections at `path`.
    public static func isListening(path: String) -> Bool {
        guard let fd = try? openSocket(path: path) else { return false }
        Darwin.close(fd)
        return true
    }

    static func openSocket(path: String) throws -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        let bytes = Array(path.utf8)
        guard bytes.count < capacity else { throw LocalTransportError.pathTooLong(path) }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw LocalTransportError.system(call: "socket", code: errno) }
        var on: Int32 = 1
        // A write to a closed peer must fail with EPIPE, not kill the app.
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let code = errno
            Darwin.close(fd)
            throw LocalTransportError.system(call: "connect", code: code)
        }
        return fd
    }

    private func startReading() {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: readQueue)
        var framer = LineFramer()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let count = chunk.withUnsafeMutableBytes { Darwin.read(self.fd, $0.baseAddress, $0.count) }
            if count > 0 {
                do {
                    for line in try framer.append(Data(chunk[0..<count])) {
                        self.continuation.yield(line)
                    }
                } catch {
                    self.finish(error)
                }
            } else if count == 0 {
                self.finish(nil)
            } else if errno != EAGAIN && errno != EINTR {
                self.finish(LocalTransportError.system(call: "read", code: errno))
            }
        }
        source.setCancelHandler { [fd] in Darwin.close(fd) }
        self.source = source
        source.resume()
    }

    private func finish(_ error: Error?) {
        lock.lock()
        let wasClosed = isClosed
        isClosed = true
        let source = self.source
        self.source = nil
        lock.unlock()
        guard !wasClosed else { return }
        if let error { continuation.finish(throwing: error) } else { continuation.finish() }
        source?.cancel()
    }

    public func send(_ line: String) async throws {
        var bytes = Array(line.utf8)
        bytes.append(0x0A)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writeQueue.async { [self] in
                lock.lock()
                let closed = isClosed
                lock.unlock()
                if closed { return continuation.resume(throwing: LocalTransportError.closed) }
                var written = 0
                while written < bytes.count {
                    let count = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + written, bytes.count - written) }
                    if count > 0 {
                        written += count
                    } else if count < 0 && errno == EINTR {
                        continue
                    } else {
                        return continuation.resume(throwing: LocalTransportError.system(call: "write", code: errno))
                    }
                }
                continuation.resume()
            }
        }
    }

    public func lines() -> AsyncThrowingStream<String, Error> { stream }

    public func close() {
        // `shutdown` wakes a blocked write and the reader; the source's cancel handler then
        // closes the descriptor, so it is never used after it could be reused.
        lock.lock()
        if !isClosed { Darwin.shutdown(fd, SHUT_RDWR) }
        lock.unlock()
        finish(nil)
    }

    deinit {
        source?.cancel()
    }
}

#endif

// MARK: - Scripted

/// An in-memory connection for tests and demo mode.
///
/// Lines the client sends are recorded and handed to `onSend`, whose returned lines are
/// delivered back as if the daemon had written them. `push(_:)` delivers a line at any time,
/// and `disconnect(error:)` ends the connection the way a daemon restart would.
public final class ScriptedLocalTransport: LocalTransport, @unchecked Sendable {
    public typealias Responder = @Sendable (_ line: String, _ transport: ScriptedLocalTransport) -> [String]

    private let lock = NSLock()
    private var sent: [String] = []
    private var isClosed = false
    private let responder: Responder?
    private let stream: AsyncThrowingStream<String, Error>
    private let continuation: AsyncThrowingStream<String, Error>.Continuation
    /// Called once when the connection ends, from either side.
    public var onClose: (@Sendable () -> Void)?

    public init(responder: Responder? = nil) {
        self.responder = responder
        (stream, continuation) = AsyncThrowingStream.makeStream(of: String.self, throwing: Error.self)
    }

    /// Every line the client has sent, in order.
    public var sentLines: [String] {
        lock.lock(); defer { lock.unlock() }
        return sent
    }

    /// True after `close()` or `disconnect(error:)`.
    public var closed: Bool {
        lock.lock(); defer { lock.unlock() }
        return isClosed
    }

    /// Delivers one line to the client.
    public func push(_ line: String) {
        lock.lock()
        let closed = isClosed
        lock.unlock()
        if !closed { continuation.yield(line) }
    }

    /// Ends the connection; the client sees the stream finish, or fail with `error`.
    public func disconnect(error: Error? = nil) {
        lock.lock()
        let wasClosed = isClosed
        isClosed = true
        let onClose = self.onClose
        lock.unlock()
        guard !wasClosed else { return }
        if let error { continuation.finish(throwing: error) } else { continuation.finish() }
        onClose?()
    }

    public func send(_ line: String) async throws {
        guard record(line) else { throw LocalTransportError.closed }
        for reply in responder?(line, self) ?? [] { push(reply) }
    }

    /// Records a sent line; false when the connection is closed.
    private func record(_ line: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if !isClosed { sent.append(line) }
        return !isClosed
    }

    public func lines() -> AsyncThrowingStream<String, Error> { stream }

    public func close() { disconnect() }
}
