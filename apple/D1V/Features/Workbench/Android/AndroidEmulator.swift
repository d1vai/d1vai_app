#if os(macOS)
import CoreGraphics
import Foundation

/// A virtual device that is running, and how to reach its controls.
struct AndroidEmulator: Equatable, Sendable {
    let name: String
    let serial: String
    let port: UInt16
    let token: String?
    /// The screen's size in pixels, upright. Touches are given in it.
    let screen: CGSize

    /// Every running emulator leaves a file here, whoever started it.
    static var runningFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/TemporaryItems/avd/running")
    }

    static func running(in folder: URL = runningFolder) -> [AndroidEmulator] {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return entries.compactMap { entry in
            // One that crashed leaves its file behind.
            guard entry.hasPrefix("pid_"), entry.hasSuffix(".ini"), let pid = pid_t(entry.dropFirst(4).dropLast(4)),
                  pid > 0, kill(pid, 0) == 0,
                  let settings = AndroidSDK.settings(folder.appendingPathComponent(entry)) else { return nil }
            return AndroidEmulator(settings)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    init?(_ settings: [String: String]) {
        guard let port = settings["grpc.port"].flatMap(UInt16.init), port > 0,
              let console = settings["port.serial"].flatMap(UInt16.init),
              // The id is the file's name; the name can be one made for people.
              let name = settings["avd.id"].flatMap({ $0.hasPrefix("<") ? nil : $0 }) ?? settings["avd.name"] else { return nil }
        let config = settings["avd.dir"].flatMap { AndroidSDK.settings(URL(fileURLWithPath: $0).appendingPathComponent("config.ini")) }
        let width = config?["hw.lcd.width"].flatMap(Double.init) ?? 0, height = config?["hw.lcd.height"].flatMap(Double.init) ?? 0
        self.name = name
        self.serial = "emulator-\(console)"
        self.port = port
        self.token = settings["grpc.token"].flatMap { $0.isEmpty ? nil : $0 }
        self.screen = width > 0 && height > 0 ? CGSize(width: width, height: height) : CGSize(width: 1080, height: 2400)
    }

    /// Starts a device without a window of its own. It goes on when the tab, or D1V, closes.
    static func start(_ name: String, sdk: AndroidSDK) throws {
        let process = Process()
        process.executableURL = sdk.emulator
        // Without a window the emulator would draw with the processor, which slows the whole Mac.
        process.arguments = ["-avd", name, "-no-window", "-no-boot-anim", "-gpu", "host"]
        var environment = ProcessInfo.processInfo.environment
        environment["ANDROID_HOME"] = sdk.root.path
        environment["ANDROID_SDK_ROOT"] = nil
        environment["ANDROID_AVD_HOME"] = sdk.devicesFolder.path
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    /// Whether a phone or tablet is plugged in, which commands then mean rather than an emulator.
    static func hasPhysicalDevice(_ sdk: AndroidSDK) async -> Bool {
        guard let data = try? await SimulatorBridge.run(["devices"], executable: sdk.adb.path) else { return false }
        return hasPhysicalDevice(String(decoding: data, as: UTF8.self))
    }

    static func hasPhysicalDevice(_ list: String) -> Bool {
        list.split(whereSeparator: \.isNewline).contains { $0.hasSuffix("\tdevice") && !$0.hasPrefix("emulator-") }
    }
}

/// The screen and the controls of one running emulator.
final class AndroidConnection: Sendable {
    struct Frame: @unchecked Sendable {
        let image: CGImage
        /// Quarter turns of the device, as Android counts them.
        let rotation: Int
    }

    enum Key: String { case back = "GoBack", home = "GoHome", overview = "AppSwitch" }

    let device: AndroidEmulator
    private let channel: EmulatorChannel

    init(_ device: AndroidEmulator) throws {
        self.device = device
        channel = try EmulatorChannel(port: device.port, token: device.token)
    }

    func close() { channel.close() }

    /// Whether Android has finished starting.
    func booted() async throws -> Bool {
        var reader = ProtoReader(try await channel.call("getStatus"))
        while let (field, value) = reader.next() {
            if field == 3, case .int(let flag) = value { return flag != 0 }
        }
        return false
    }

    /// A frame whenever the screen changes. Ends when the emulator does.
    func frames() -> AsyncStream<Frame> {
        var request = ProtoWriter()
        request.int(1, 1)
        request.int(3, 1440)
        request.int(4, 1440)
        let format = request.data
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            continuation.onTermination = { [channel] _ in channel.close() }
            let started = channel.start("streamScreenshot", format, message: {
                if let frame = Self.frame($0) { continuation.yield(frame) }
            }, end: { continuation.finish() })
            if !started { continuation.finish() }
        }
    }

    /// Nil also for the empty picture of a screen that is off.
    static func frame(_ message: Data) -> Frame? {
        var width = 0, height = 0, rotation = 0, pixels = Data()
        var reader = ProtoReader(message)
        while let (field, value) = reader.next() {
            guard case .bytes(let data) = value else { continue }
            if field == 4 { pixels = data }
            guard field == 1 else { continue }
            var format = ProtoReader(data)
            while let (field, value) = format.next() {
                switch (field, value) {
                case (3, .int(let number)): width = Int(truncatingIfNeeded: number)
                case (4, .int(let number)): height = Int(truncatingIfNeeded: number)
                case (2, .bytes(let data)):
                    var turn = ProtoReader(data)
                    while let (field, value) = turn.next() {
                        if field == 1, case .int(let number) = value { rotation = Int(number & 3) }
                    }
                default: break
                }
            }
        }
        guard (1...8192).contains(width), (1...8192).contains(height), pixels.count == width * height * 4,
              let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        return Frame(image: image, rotation: rotation)
    }

    /// `point` is a fraction of the picture shown, which is turned with the device; the emulator
    /// wants pixels of the upright screen.
    static func pixel(_ point: CGPoint, rotation: Int, screen: CGSize) -> CGPoint {
        let x = max(0, min(1, point.x)), y = max(0, min(1, point.y))
        let upright: CGPoint
        switch rotation & 3 {
        case 1: upright = CGPoint(x: 1 - y, y: x)
        case 2: upright = CGPoint(x: 1 - x, y: 1 - y)
        case 3: upright = CGPoint(x: y, y: 1 - x)
        default: upright = CGPoint(x: x, y: y)
        }
        return CGPoint(x: (upright.x * (screen.width - 1)).rounded(), y: (upright.y * (screen.height - 1)).rounded())
    }

    func touch(_ point: CGPoint, rotation: Int, down: Bool) {
        let pixel = Self.pixel(point, rotation: rotation, screen: device.screen)
        var event = ProtoWriter()
        event.message(1) {
            $0.int(1, Int(pixel.x))
            $0.int(2, Int(pixel.y))
            $0.int(4, down ? 512 : 0)
        }
        channel.start("sendTouch", event.data)
    }

    func press(_ key: Key) { press(key.rawValue) }

    /// A key by its web name: "Enter", "ArrowUp" …
    func press(_ key: String) {
        var event = ProtoWriter()
        event.int(2, 2)
        event.string(4, key)
        channel.start("sendKey", event.data)
    }

    /// Android's key events only know ASCII. Anything else goes over the clipboard.
    func type(_ text: String) {
        guard text.utf8.allSatisfy({ (0x20..<0x7f).contains($0) }), text.utf8.count <= 64 else { return paste(text) }
        var event = ProtoWriter()
        event.string(5, text)
        channel.start("sendKey", event.data)
    }

    func paste(_ text: String) {
        var clip = ProtoWriter()
        clip.string(1, text)
        channel.start("setClipboard", clip.data, end: { [channel] in
            var event = ProtoWriter()
            event.int(1, 1)
            event.int(2, 2)
            // KEY_PASTE.
            event.int(3, 135)
            channel.start("sendKey", event.data)
        })
    }

    func turn(landscape: Bool) {
        var model = ProtoWriter()
        model.int(1, 1)
        model.message(3) { $0.floats(1, [0, 0, landscape ? 90 : 0]) }
        channel.start("setPhysicalModel", model.data)
    }
}
#endif
