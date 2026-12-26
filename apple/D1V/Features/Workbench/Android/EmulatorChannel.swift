#if os(macOS)
import Foundation

/// The few protobuf wire rules the emulator's messages need.
struct ProtoWriter {
    private(set) var data = Data()

    mutating func varint(_ value: UInt64) {
        var rest = value
        while rest >= 0x80 { data.append(UInt8(rest & 0x7f) | 0x80); rest >>= 7 }
        data.append(UInt8(rest))
    }

    mutating func int(_ field: Int, _ value: Int) {
        guard value != 0 else { return }
        varint(UInt64(field << 3))
        varint(UInt64(bitPattern: Int64(value)))
    }

    mutating func bytes(_ field: Int, _ value: Data) {
        varint(UInt64(field << 3 | 2))
        varint(UInt64(value.count))
        data.append(value)
    }

    mutating func string(_ field: Int, _ value: String) { bytes(field, Data(value.utf8)) }

    mutating func message(_ field: Int, _ build: (inout ProtoWriter) -> Void) {
        var inner = ProtoWriter()
        build(&inner)
        bytes(field, inner.data)
    }

    /// A repeated float, packed.
    mutating func floats(_ field: Int, _ values: [Float]) {
        var raw = Data()
        for value in values { withUnsafeBytes(of: value.bitPattern.littleEndian) { raw.append(contentsOf: $0) } }
        bytes(field, raw)
    }
}

struct ProtoReader {
    enum Value { case int(UInt64), bytes(Data) }
    private let data: Data
    private var index: Data.Index

    init(_ data: Data) { self.data = data; index = data.startIndex }

    private mutating func varint() -> UInt64? {
        var result: UInt64 = 0, shift: UInt64 = 0
        while index < data.endIndex, shift < 64 {
            let byte = data[index]
            index += 1
            result |= UInt64(byte & 0x7f) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
        }
        return nil
    }

    /// The next field, or nil at the end or on malformed data.
    mutating func next() -> (field: Int, value: Value)? {
        guard index < data.endIndex, let key = varint() else { return nil }
        let field = Int(truncatingIfNeeded: key >> 3)
        let length: Int
        switch key & 7 {
        case 0: return varint().map { (field, .int($0)) }
        case 1: length = 8
        case 5: length = 4
        case 2:
            guard let count = varint(), count <= UInt64(data.endIndex - index) else { return nil }
            length = Int(count)
        default: return nil
        }
        guard data.endIndex - index >= length else { return nil }
        defer { index += length }
        return (field, .bytes(data[index..<index + length]))
    }
}

/// A gRPC client for the emulator's control port, over plain HTTP/2 to this Mac only. It knows
/// just what that needs: small requests, and replies whose headers do not matter.
final class EmulatorChannel: @unchecked Sendable {
    enum Failure: Error { case connect, closed, refused }

    private final class Call {
        var buffer = Data()
        let message: (Data) -> Void
        let end: () -> Void
        init(message: @escaping (Data) -> Void, end: @escaping () -> Void) {
            self.message = message
            self.end = end
        }
    }

    /// The largest reply taken: a frame of a tablet's screen is well below it.
    private static let limit = 64 << 20
    private static let window = 32 << 20
    private let descriptor: Int32
    private let token: String?
    private let lock = NSLock()
    private var calls: [UInt32: Call] = [:]
    private var nextStream: UInt32 = 1
    private var credit = 65_535
    private var open = true

    init(port: UInt16, token: String?) throws {
        self.token = token
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw Failure.connect }
        self.descriptor = descriptor
        var on: Int32 = 1
        setsockopt(descriptor, IPPROTO_TCP, TCP_NODELAY, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        // A stuck emulator must not hold up the caller, which can be the main thread.
        var patience = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { Darwin.close(descriptor); throw Failure.connect }
        var hello = Data("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".utf8)
        // No header table, no push, a large window and large frames.
        var settings = Data()
        for (id, value) in [(1, 0), (2, 0), (4, Self.window), (5, 1 << 20)] as [(UInt16, Int)] {
            settings.append(contentsOf: [UInt8(id >> 8), UInt8(id & 255)])
            settings.append(Self.word(UInt32(value)))
        }
        hello.append(Self.frame(4, 0, 0, settings))
        hello.append(Self.frame(8, 0, 0, Self.word(UInt32(Self.window - 65_535))))
        _ = write(hello)
        // The thread keeps the channel alive until the socket is shut.
        Thread.detachNewThread { self.read() }
    }

    func close() {
        // Under the lock: the reader gives the descriptor back, and its number could be reused.
        lock.lock()
        if open { shutdown(descriptor, SHUT_RDWR) }
        open = false
        lock.unlock()
    }

    /// Starts a call. `message` gets every reply and `end` its end, both on the reader's thread.
    @discardableResult
    func start(_ method: String, _ request: Data, message: @escaping (Data) -> Void = { _ in },
               end: @escaping () -> Void = {}) -> Bool {
        var headers = Data()
        var fields = [(":method", "POST"), (":scheme", "http"), (":path", "/android.emulation.control.EmulatorController/" + method),
                      (":authority", "localhost"), ("te", "trailers"), ("content-type", "application/grpc")]
        if let token { fields.append(("authorization", "Bearer " + token)) }
        for (name, value) in fields {
            headers.append(0)
            for text in [name, value] {
                headers.append(Self.length(text.utf8.count))
                headers.append(contentsOf: Array(text.utf8))
            }
        }
        var body = Data([0])
        body.append(Self.word(UInt32(request.count)))
        body.append(request)
        lock.lock()
        guard open, credit >= body.count, headers.count <= 16_384, body.count <= 16_384 else {
            lock.unlock()
            return false
        }
        credit -= body.count
        let stream = nextStream
        nextStream += 2
        calls[stream] = Call(message: message, end: end)
        // Under the lock: streams must open in the order of their numbers.
        let sent = send(Self.frame(1, 4, stream, headers) + Self.frame(0, 1, stream, body))
        if !sent { calls[stream] = nil }
        lock.unlock()
        if !sent { close() }
        return sent
    }

    /// One request, one reply.
    func call(_ method: String, _ request: Data = Data()) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            var reply: Data?
            var done = false
            let started = start(method, request, message: { reply = $0 }, end: {
                guard !done else { return }
                done = true
                if let reply { continuation.resume(returning: reply) }
                else { continuation.resume(throwing: Failure.refused) }
            })
            if !started { continuation.resume(throwing: Failure.closed) }
        }
    }

    // MARK: HTTP/2

    private static func word(_ value: UInt32) -> Data {
        Data([UInt8(value >> 24), UInt8(value >> 16 & 255), UInt8(value >> 8 & 255), UInt8(value & 255)])
    }

    /// An HPACK string length, without Huffman coding.
    private static func length(_ count: Int) -> Data {
        guard count >= 127 else { return Data([UInt8(count)]) }
        var result = Data([127]), rest = count - 127
        while rest >= 128 { result.append(UInt8(rest & 127) | 128); rest >>= 7 }
        result.append(UInt8(rest))
        return result
    }

    private static func frame(_ type: UInt8, _ flags: UInt8, _ stream: UInt32, _ payload: Data) -> Data {
        var result = Data(word(UInt32(payload.count)).dropFirst())
        result.append(contentsOf: [type, flags])
        result.append(word(stream))
        result.append(payload)
        return result
    }

    private func write(_ data: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return send(data)
    }

    /// Only with the lock held, or two frames could mix.
    private func send(_ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let count = Darwin.write(descriptor, raw.baseAddress! + offset, raw.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
    }

    private func receive(_ count: Int) -> Data? {
        guard count > 0 else { return Data() }
        var data = Data(count: count)
        let complete = data.withUnsafeMutableBytes { raw in
            var offset = 0
            while offset < count {
                let got = Darwin.read(descriptor, raw.baseAddress! + offset, count - offset)
                if got < 0, errno == EINTR { continue }
                guard got > 0 else { return false }
                offset += got
            }
            return true
        }
        return complete ? data : nil
    }

    private func read() {
        while let header = receive(9) {
            let size = Int(header[0]) << 16 | Int(header[1]) << 8 | Int(header[2])
            let type = header[3], flags = header[4]
            let stream = header[5...8].reduce(UInt32(0)) { $0 << 8 | UInt32($1) } & 0x7fff_ffff
            guard size <= 1 << 20, let payload = receive(size) else { break }
            var alive = true
            switch type {
            case 0: alive = take(payload, flags: flags, stream: stream)
            case 1: if flags & 1 != 0 { finish(stream) }
            case 3: finish(stream)
            case 4: if flags & 1 == 0 { alive = write(Self.frame(4, 1, 0, Data())) }
            case 6: if flags & 1 == 0 { alive = write(Self.frame(6, 1, 0, payload)) }
            case 7: alive = false
            case 8:
                if stream == 0, size == 4 {
                    lock.lock()
                    credit += Int(payload.reduce(UInt32(0)) { $0 << 8 | UInt32($1) } & 0x7fff_ffff)
                    lock.unlock()
                }
            default: break
            }
            if !alive { break }
        }
        close()
        lock.lock()
        let left = calls.values
        calls = [:]
        Darwin.close(descriptor)
        lock.unlock()
        left.forEach { $0.end() }
    }

    private func finish(_ stream: UInt32) {
        lock.lock()
        let call = calls.removeValue(forKey: stream)
        lock.unlock()
        call?.end()
    }

    private func take(_ payload: Data, flags: UInt8, stream: UInt32) -> Bool {
        lock.lock()
        let call = calls[stream]
        lock.unlock()
        if !payload.isEmpty {
            // Both windows are refilled as soon as the data has been read.
            var update = Self.frame(8, 0, 0, Self.word(UInt32(payload.count)))
            if flags & 1 == 0 { update.append(Self.frame(8, 0, stream, Self.word(UInt32(payload.count)))) }
            guard write(update) else { return false }
        }
        if let call {
            var content = payload
            if flags & 8 != 0 {
                guard let pad = payload.first, Int(pad) < payload.count else { return false }
                content = Data(payload.dropFirst().dropLast(Int(pad)))
            }
            call.buffer.append(content)
            while call.buffer.count >= 5 {
                let start = call.buffer.startIndex
                let size = call.buffer[start + 1..<start + 5].reduce(0) { $0 << 8 | Int($1) }
                guard call.buffer[start] == 0, size <= Self.limit else { return false }
                guard call.buffer.count >= size + 5 else {
                    call.buffer.reserveCapacity(size + 5)
                    break
                }
                call.message(Data(call.buffer[start + 5..<start + 5 + size]))
                call.buffer = Data(call.buffer[(start + 5 + size)...])
            }
        }
        if flags & 1 != 0 { finish(stream) }
        return true
    }
}
#endif
