#if os(macOS)
import XCTest
@testable import D1V

@MainActor
final class AndroidEmulatorTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func write(_ path: String, _ text: String = "", executable: Bool = false) throws {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        if executable { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
    }

    func testTheMostCompleteSDKIsUsedAndSaysWhatItLacks() throws {
        let avd = folder.appendingPathComponent("avd"), image = "system-images/android-36/google_apis/" + AndroidSDK.abi
        let folders = ["none", "tools", "full"].map { folder.appendingPathComponent($0) }
        XCTAssertNil(AndroidSDK.locate(in: folders, devicesFolder: avd))
        try write("tools/platform-tools/adb", executable: true)
        XCTAssertEqual(AndroidSDK.locate(in: folders, devicesFolder: avd)?.missing, [.emulator, .systemImage, .device])
        try write("full/platform-tools/adb", executable: true)
        try write("full/emulator/emulator", executable: true)
        try write("full/\(image)/system.img")
        let sdk = try XCTUnwrap(AndroidSDK.locate(in: folders, devicesFolder: avd))
        XCTAssertEqual(sdk.root.lastPathComponent, "full")
        XCTAssertEqual(sdk.missing, [.device])
        // A device whose image was removed cannot start.
        try write("avd/Old.ini", "path=\(avd.path)/Old.avd\n")
        try write("avd/Old.avd/config.ini", "image.sysdir.1=system-images/android-30/google_apis/\(AndroidSDK.abi)/\n")
        try write("avd/Phone.ini", "path=/moved/away/Phone.avd\n")
        try write("avd/Phone.avd/config.ini", "image.sysdir.1 = \(image)/\n")
        XCTAssertEqual(sdk.devices, ["Phone"])
        XCTAssertTrue(sdk.missing.isEmpty)
    }

    func testRunningEmulatorsAreReadFromTheirFiles() throws {
        try write("phone.avd/config.ini", "hw.lcd.width=1440\nhw.lcd.height=3120\n")
        let text = "avd.id=Phone\navd.name=My Phone\nport.serial=5556\ngrpc.port=8556\ngrpc.token=abc\navd.dir=\(folder.path)/phone.avd\n"
        try write("run/pid_\(getpid()).ini", text)
        try write("run/pid_999999.ini", text)
        let running = AndroidEmulator.running(in: folder.appendingPathComponent("run"))
        XCTAssertEqual(running.count, 1, "one that is gone was listed")
        let phone = try XCTUnwrap(running.first)
        XCTAssertEqual([phone.name, phone.serial, phone.token], ["Phone", "emulator-5556", "abc"])
        XCTAssertEqual(phone.screen, CGSize(width: 1440, height: 3120))
        XCTAssertTrue(AndroidEmulator.hasPhysicalDevice("List of devices attached\nR5CT\tdevice\n"))
        XCTAssertFalse(AndroidEmulator.hasPhysicalDevice("List of devices attached\nemulator-5554\tdevice\nR5CT\tunauthorized\n"))
    }

    func testFramesAndTouchesFollowTheRotation() throws {
        var message = ProtoWriter()
        message.message(1) { $0.int(1, 1); $0.message(2) { $0.int(1, 1) }; $0.int(3, 2); $0.int(4, 1) }
        message.bytes(4, Data([255, 0, 0, 255, 0, 255, 0, 255]))
        let frame = try XCTUnwrap(AndroidConnection.frame(message.data))
        XCTAssertEqual([frame.image.width, frame.image.height, frame.rotation], [2, 1, 1])
        XCTAssertNil(AndroidConnection.frame(message.data.dropLast()))
        XCTAssertNil(AndroidConnection.frame(Data()), "the empty picture of a dark screen")

        let screen = CGSize(width: 101, height: 201)
        func pixel(_ x: Double, _ y: Double, _ turn: Int) -> CGPoint {
            AndroidConnection.pixel(CGPoint(x: x, y: y), rotation: turn, screen: screen)
        }
        XCTAssertEqual(pixel(0.25, 0.5, 0), CGPoint(x: 25, y: 100))
        XCTAssertEqual(pixel(0.25, 0.5, 2), CGPoint(x: 75, y: 100))
        XCTAssertEqual(pixel(2, -1, 0), CGPoint(x: 100, y: 0), "outside the screen")
        XCTAssertEqual(pixel(0, 0, 1), CGPoint(x: 100, y: 0))
        XCTAssertEqual(pixel(0, 0, 3), CGPoint(x: 0, y: 200))
    }

    func testOnlyCommandsThatPutAnAppOnADeviceOpenTheTab() {
        for command in ["adb install -r app.apk", "/sdk/platform-tools/adb -s emulator-5554 shell am start -n a/.B",
                        "cd android && ./gradlew :app:installDebug", "npx expo run:android", "flutter run -d emulator-5554"] {
            XCTAssertTrue(AndroidEmulatorTrigger.showsApp(command), command)
        }
        for command in ["adb devices", "./gradlew assembleDebug", "npm install", "adb version && npm install", "flutter run -d chrome"] {
            XCTAssertFalse(AndroidEmulatorTrigger.showsApp(command), command)
        }
        XCTAssertFalse(AndroidEmulatorTrigger.needsDevice("npx react-native run-android"))
        XCTAssertTrue(AndroidEmulatorTrigger.needsDevice("adb install app.apk"))
    }

    func testClosingTheTabKeepsItClosed() throws {
        var tabs = InspectorTabs.initial
        tabs.open(.android)
        XCTAssertFalse(tabs.dismissedAndroid)
        tabs.close(.android)
        let kept = try JSONDecoder().decode(InspectorTabs.self, from: JSONEncoder().encode(tabs))
        XCTAssertTrue(kept.dismissedAndroid)
    }
}
#endif
