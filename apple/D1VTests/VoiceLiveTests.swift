#if os(macOS)
import AppKit
import Speech
import SwiftUI
import XCTest
@testable import D1V

/// Voice control against the real Mac: speech recognition of spoken commands (generated with
/// the system voice) and the executor acting on Calculator.
///
/// These need permissions and take the screen for a moment, so each part skips unless it can
/// run: the speech part needs Speech Recognition allowed for D1V; the acting part needs
/// Accessibility and `TEST_RUNNER_VOICE_LIVE=1`.
@MainActor
final class VoiceLiveTests: XCTestCase {
    private static let commands: [(language: String, voice: String, said: String)] = [
        ("zh-CN", "Tingting", "打开计算器"), ("zh-CN", "Tingting", "新建标签页"), ("zh-CN", "Tingting", "向下滚动"),
        ("zh-CN", "Tingting", "关闭窗口"), ("zh-CN", "Tingting", "音量调到五十"), ("zh-CN", "Tingting", "刷新页面"),
        ("zh-CN", "Tingting", "打开系统设置"), ("zh-CN", "Tingting", "静音"), ("zh-CN", "Tingting", "截图"),
        ("zh-CN", "Tingting", "搜索明天的天气"), ("zh-CN", "Tingting", "全选然后复制"), ("zh-CN", "Tingting", "返回上一页"),
        ("en-US", "Samantha", "open calculator"), ("en-US", "Samantha", "new tab"), ("en-US", "Samantha", "scroll down"),
        ("en-US", "Samantha", "close window"), ("en-US", "Samantha", "set volume to thirty"), ("en-US", "Samantha", "open Safari"),
        ("en-US", "Samantha", "search for the weather tomorrow"), ("en-US", "Samantha", "take a screenshot"),
        ("en-US", "Samantha", "select all and then copy"), ("en-US", "Samantha", "go back"),
    ]

    private func speak(_ text: String, voice: String, to url: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = ["-v", voice, "-o", url.path, "--data-format=LEI16@16000", text]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw XCTSkip("The voice \(voice) is not installed.") }
    }

    /// Spoken commands, recognized on this Mac, must come out as the same local steps as the
    /// written sentence. Prints the recognition time of each.
    func testSpokenCommandsAreRecognizedAndRouted() async throws {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw XCTSkip("Speech Recognition is not allowed for D1V (status \(SFSpeechRecognizer.authorizationStatus().rawValue)).")
        }
        let index = VoiceAppIndex.scan()
        let context = VoiceContext { index.find($0) }
        let hints = index.displayNames
        let recognizer = VoiceSpeechRecognizer()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("voice-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        var right = 0
        var times: [Double] = []
        for (number, command) in Self.commands.enumerated() {
            let file = folder.appendingPathComponent("\(number).wav")
            try speak(command.said, voice: command.voice, to: file)
            let start = ContinuousClock.now
            let heard: String
            do {
                heard = try await recognizer.transcribe(file: file, language: command.language, hints: hints)
            } catch {
                print("voice live: “\(command.said)” failed: \(error.localizedDescription)")
                continue
            }
            let elapsed = ContinuousClock.now - start
            let milliseconds = Double(elapsed.components.seconds) * 1_000 + Double(elapsed.components.attoseconds) / 1e15
            times.append(milliseconds)
            let expected = VoiceCommandRouter.route(command.said, context: context)
            let actual = VoiceCommandRouter.route(heard, context: context)
            let same = expected == actual
            if same { right += 1 }
            print("voice live: \(same ? "ok  " : "MISS") “\(command.said)” → “\(heard)” in \(Int(milliseconds)) ms, on device: \(recognizer.isOnDevice(command.language))")
        }
        let sorted = times.sorted()
        if !sorted.isEmpty {
            print("voice live: \(right)/\(Self.commands.count) routed the same; recognition p50 \(Int(sorted[sorted.count / 2])) ms, max \(Int(sorted.last!)) ms")
        }
        XCTAssertGreaterThanOrEqual(Double(right) / Double(Self.commands.count), 0.8, "too many spoken commands were misheard")
    }

    /// Opens Calculator, presses its buttons by name and by typing, and checks the display.
    func testExecutorActsOnCalculator() async throws {
        guard ProcessInfo.processInfo.environment["VOICE_LIVE"] == "1" else { throw XCTSkip("Set TEST_RUNNER_VOICE_LIVE=1 to act on the real screen.") }
        guard AXIsProcessTrusted() else { throw XCTSkip("Accessibility is not allowed for this build of D1V.") }
        let index = VoiceAppIndex.scan()
        let context = VoiceContext { index.find($0) }
        let executor = VoiceActionExecutor()
        let previous = NSWorkspace.shared.frontmostApplication

        func run(_ sentence: String) async throws -> (String, Int) {
            guard case .local(let steps) = VoiceCommandRouter.route(sentence, context: context) else {
                XCTFail("“\(sentence)” is not a local command")
                return ("", 0)
            }
            let start = ContinuousClock.now
            var last = ""
            for step in steps { last = try await executor.run(step) }
            let elapsed = ContinuousClock.now - start
            let milliseconds = Int(elapsed.components.seconds) * 1_000 + Int(elapsed.components.attoseconds / 1_000_000_000_000_000)
            print("voice live: “\(sentence)” → \(last) in \(milliseconds) ms")
            return (last, milliseconds)
        }

        _ = try await run("打开计算器")
        var calculator: NSRunningApplication?
        for _ in 0..<40 {
            calculator = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.calculator").first
            if calculator?.isActive == true, VoiceActionExecutor.focusedWindow(pid: calculator!.processIdentifier) != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let app = try XCTUnwrap(calculator)
        XCTAssertTrue(app.isActive, "Calculator is in front")
        defer {
            app.terminate()
            previous?.activate()
        }
        try await Task.sleep(for: .milliseconds(400))

        // Clear, then 7 × 8 = by the names of the buttons.
        _ = try await run("按 escape")
        let (_, first) = try await run("点击 7")
        _ = try await run("click multiply")
        _ = try await run("点击 8")
        let (_, last) = try await run("click equals")
        try await Task.sleep(for: .milliseconds(300))
        let product = try display(of: app.processIdentifier)
        XCTAssertTrue(product.contains("56"), "7 × 8 shows 56, got \(product)")
        XCTAssertLessThan(max(first, last), 600, "finding a button by name is quick")

        // The same through typed keys.
        _ = try await run("按 escape")
        _ = try await run("输入 12+30=")
        try await Task.sleep(for: .milliseconds(400))
        let sum = try display(of: app.processIdentifier)
        XCTAssertTrue(sum.contains("42"), "12 + 30 shows 42, got \(sum)")

        // A name that is not there is reported, not guessed.
        do {
            _ = try await executor.run(.click("一个不存在的按钮"))
            XCTFail("found a button that does not exist")
        } catch VoiceActionExecutor.Failure.notFound {
        }

        // Volume: set, read back, restore.
        if let before = SystemVolume.get() {
            _ = try await run("音量调到二十")
            XCTAssertEqual(SystemVolume.get() ?? -1, 0.2, accuracy: 0.03)
            XCTAssertTrue(SystemVolume.set(before))
        }

        let (_, shortcut) = try await run("最小化")
        XCTAssertLessThan(shortcut, 50, "a shortcut is posted in milliseconds")
    }

    /// Draws the settings section and the pill in each state to PNG files, to look at.
    func testRendersSettingsAndPill() throws {
        guard let folder = ProcessInfo.processInfo.environment["VOICE_SNAPSHOT_DIR"], !folder.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_VOICE_SNAPSHOT_DIR to a folder for the pictures.")
        }
        func write<V: View>(_ view: V, size: CGSize, name: String, dark: Bool) throws {
            let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.frame = CGRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = host.appearance
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
        for dark in [true, false] {
            let suffix = dark ? "dark" : "light"
            try write(Form { VoiceControlSettingsSection() }.formStyle(.grouped), size: CGSize(width: 620, height: 640), name: "settings-\(suffix)", dark: dark)
            let states: [(String, VoiceHUDModel.Phase, String, String)] = [
                ("listening", .listening, "打开计算器", ""), ("done", .done, "set volume to forty", "Volume 40%"),
                ("confirm", .confirm, "quit calculator", "Quit Calculator? Tap fn to confirm"), ("failed", .failed, "", "Voice control needs the microphone and speech recognition"),
                ("working", .working, "summarize this page", "summarize this page"),
            ]
            // The three ways of listening.
            for (name, mode, transcript, draft) in [("dictating", VoiceHUDModel.Mode.dictation, "", ""), ("command", .control, "", ""), ("handsfree", .continuous, "", ""),
                                                    ("handsfree-heard", .continuous, "音量调到五十", "五十"),
                                                    ("dictating-heard", .dictation, "Hello world, this is a longer dictation that", " dictation that"),
                                                    ("dictating-two-lines", .dictation, "现在我按住 fn 说话的时候，这个字幕会一直闪跳，并且输入的内容比较多的时候会有问题", "会有问题"),
                                                    ("dictating-long", .dictation, "现在我按住 fn 说话的时候，这个字幕会一直闪跳，并且输入的内容比较多的时候会有问题，所以需要让已经显示的文字保持在原来的行里不动，新的文字接在后面，超过三行以后整体向上滚动，只显示最新的三行内容", "三行内容")] {
                let model = VoiceHUDModel()
                model.phase = .listening
                model.mode = mode
                model.transcript = transcript
                model.draft = draft
                model.level = 0.5
                try write(VoiceHUDView(model: model).background(dark ? Color.black : Color.white), size: CGSize(width: 720, height: 150), name: "pill-\(name)-\(suffix)", dark: dark)
            }
            try write(Form { VoiceControlSettingsSection() }.formStyle(.grouped).environment(\.locale, Locale(identifier: "zh-Hans")), size: CGSize(width: 620, height: 640), name: "settings-zh-\(suffix)", dark: dark)
            for (name, phase, transcript, message) in states {
                let model = VoiceHUDModel()
                model.phase = phase
                model.transcript = transcript
                model.message = message
                model.level = 0.6
                try write(VoiceHUDView(model: model).background(dark ? Color.black : Color.white), size: CGSize(width: 720, height: 150), name: "pill-\(name)-\(suffix)", dark: dark)
            }
        }
    }

    /// Every text Calculator's window shows, joined.
    private func display(of pid: pid_t) throws -> String {
        let window = try XCTUnwrap(VoiceActionExecutor.focusedWindow(pid: pid) ?? {
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString, &value)
            return (value as? [AXUIElement])?.first
        }())
        var texts: [String] = []
        var queue = [window]
        var visited = 0
        while let element = queue.popLast(), visited < 2_000 {
            visited += 1
            if VoiceActionExecutor.string(element, kAXRoleAttribute) == "AXStaticText", let value = VoiceActionExecutor.string(element, kAXValueAttribute) {
                texts.append(value)
            }
            var children: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success, let list = children as? [AXUIElement] {
                queue.append(contentsOf: list)
            }
        }
        // Calculator groups digits with invisible marks and spaces.
        return texts.joined(separator: " ").unicodeScalars.filter { $0.isASCII }.map(String.init).joined().replacingOccurrences(of: ",", with: "")
    }
}
#endif
