#if os(macOS)
import Foundation
import CoreGraphics

/// Only devices returned by the local Xcode installation can be addressed.
enum SimulatorBridge {
    struct Device: Decodable, Identifiable, Equatable {
        let udid: String
        let name: String
        let state: String
        var id: String { udid }
    }

    /// Replaced by tests.
    static var xcrun: String { get { tools.xcrun } set { tools.xcrun = newValue } }
    static var helper: URL { get { tools.helper } set { tools.helper = newValue } }
    nonisolated(unsafe) private static var tools = (
        xcrun: "/usr/bin/xcrun",
        helper: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/d1v-ios-sim"))

    static func run(_ arguments: [String], executable: String = xcrun) async throws -> Data {
        try await Task.detached(priority: .utility) {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            try process.run()
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: timeout)
            defer { timeout.cancel() }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
            return data
        }.value
    }

    static func devices() async throws -> [Device] {
        struct List: Decodable { let devices: [String: [Device]] }
        let data = try await run(["simctl", "list", "devices", "available", "-j"])
        return try JSONDecoder().decode(List.self, from: data).devices
            .filter { $0.key.contains(".iOS-") }.flatMap(\.value)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func screenshot(_ id: String) async throws -> Data {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try await run(["simctl", "io", id, "screenshot", "--type=jpeg", file.path])
        return try Data(contentsOf: file)
    }

    static func gesture(from: CGPoint, to: CGPoint, swipe: Bool, rotation: UInt8) -> String {
        func point(_ p: CGPoint) -> String {
            "\(max(0, min(1, p.x))) \(max(0, min(1, p.y)))"
        }
        return swipe ? "swipe \(rotation) \(point(from)) \(point(to))" : "tap \(rotation) \(point(from))"
    }

    struct Frame {
        let device: Device
        let rotation: UInt8
        let image: CGImage

        static func read(from reader: FileHandle, device: Device) -> Frame? {
            let header = reader.readData(ofLength: 9)
            guard header.count == 9, header[4] < 4 else { return nil }
            let size = header.prefix(4).reduce(0) { $0 * 256 + Int($1) }
            let width = Int(header[5]) * 256 + Int(header[6])
            let height = Int(header[7]) * 256 + Int(header[8])
            let count = width * height * 4
            guard (1...1440).contains(width), (1...1440).contains(height), size == count + 5 else { return nil }
            let data = reader.readData(ofLength: count)
            guard data.count == count, let provider = CGDataProvider(data: data as CFData),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue)],
                    provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
            return Frame(device: device, rotation: header[4], image: image)
        }
    }

    /// One child owns one device. Closing the view terminates capture, and EOF on
    /// stdin also stops the child if the parent dies unexpectedly.
    final class Connection {
        let process = Process()
        private let input = Pipe()
        private let output = Pipe()

        init(_ id: String?, compact: Bool) async throws {
            let path = try await SimulatorBridge.run(["-p"], executable: "/usr/bin/xcode-select")
            try Task.checkCancellation()
            process.executableURL = SimulatorBridge.helper
            process.arguments = [id ?? "auto", String(decoding: path, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
                                 compact ? "compact" : "full"]
            // The device may shut down between isRunning and a write.
            _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
        }

        func send(_ command: String) {
            guard process.isRunning else { return }
            try? input.fileHandleForWriting.write(contentsOf: Data((command + "\n").utf8))
        }

        func frames() -> AsyncStream<Frame> {
            let reader = output.fileHandleForReading
            let child = process
            return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
                continuation.onTermination = { _ in if child.isRunning { child.terminate() } }
                DispatchQueue.global(qos: .userInitiated).async {
                    let timeout = DispatchWorkItem { if child.isRunning { child.terminate() } }
                    DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timeout)
                    defer { timeout.cancel(); continuation.finish() }
                    let header = reader.readData(ofLength: 4)
                    let length = header.reduce(0) { $0 * 256 + Int($1) }
                    guard header.count == 4, (1...65536).contains(length),
                          let device = try? JSONDecoder().decode(Device.self, from: reader.readData(ofLength: length)),
                          UUID(uuidString: device.id) != nil else { return }
                    while child.isRunning, let frame = Frame.read(from: reader, device: device) {
                        timeout.cancel()
                        if case .terminated = continuation.yield(frame) { break }
                    }
                }
            }
        }
    }
}
#endif
