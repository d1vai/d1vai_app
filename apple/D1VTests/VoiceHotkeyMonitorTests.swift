#if os(macOS)
import AppKit
import XCTest
@testable import D1V

/// The monitor fed with real key events (as AppKit delivers them), without the keyboard.
@MainActor
final class VoiceHotkeyMonitorTests: XCTestCase {
    private func flags(_ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags, at time: TimeInterval) -> NSEvent {
        NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: modifiers, timestamp: time, windowNumber: 0, context: nil,
                         characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode)!
    }

    private func key(_ keyCode: UInt16, at time: TimeInterval, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: time, windowNumber: 0, context: nil,
                         characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: keyCode)!
    }

    private func monitor(_ hotkey: VoiceHotkey) -> (VoiceHotkeyMonitor, () -> [VoiceHoldRecognizer.Output], () -> Int) {
        let monitor = VoiceHotkeyMonitor()
        var outputs: [VoiceHoldRecognizer.Output] = []
        var escapes = 0
        monitor.onOutput = { outputs.append($0) }
        monitor.onDoubleEscape = { escapes += 1 }
        monitor.start(hotkey: hotkey)
        addTeardownBlock { @MainActor in monitor.stop() }
        return (monitor, { outputs }, { escapes })
    }

    func testHoldingFnTalks() {
        let (monitor, outputs, _) = monitor(.fn)
        monitor.handle(flags(63, .function, at: 10))
        monitor.handle(flags(63, [], at: 11.5))
        XCTAssertEqual(outputs(), [.begin, .end])
    }

    func testTappingFnIsATap() {
        let (monitor, outputs, _) = monitor(.fn)
        monitor.handle(flags(63, .function, at: 10))
        monitor.handle(flags(63, [], at: 10.12))
        XCTAssertEqual(outputs(), [.begin, .tap])
    }

    func testFnWithAnotherKeyIsAShortcut() {
        let (monitor, outputs, _) = monitor(.fn)
        monitor.handle(flags(63, .function, at: 10))
        monitor.handle(key(51, at: 10.4, modifiers: .function))
        monitor.handle(flags(63, [], at: 11))
        XCTAssertEqual(outputs(), [.begin, .cancel])
    }

    func testFnWhileCommandIsHeldDoesNothing() {
        let (monitor, outputs, _) = monitor(.fn)
        monitor.handle(flags(55, .command, at: 9))
        monitor.handle(flags(63, [.command, .function], at: 10))
        monitor.handle(flags(63, .command, at: 11))
        XCTAssertEqual(outputs(), [])
    }

    func testAnotherModifierDuringTheHoldCancels() {
        let (monitor, outputs, _) = monitor(.fn)
        monitor.handle(flags(63, .function, at: 10))
        monitor.handle(flags(56, [.function, .shift], at: 10.5))
        monitor.handle(flags(63, .shift, at: 11))
        XCTAssertEqual(outputs(), [.begin, .cancel])
    }

    func testArrowKeysCarryTheFunctionFlagButAreNotTheKey() {
        let (monitor, outputs, _) = monitor(.fn)
        monitor.handle(key(125, at: 10, modifiers: [.function, .numericPad]))
        XCTAssertEqual(outputs(), [])
    }

    func testRightOptionOnlyTheRightOne() {
        let (monitor, outputs, _) = monitor(.rightOption)
        monitor.handle(flags(58, .option, at: 1))
        monitor.handle(flags(58, [], at: 2))
        XCTAssertEqual(outputs(), [])
        monitor.handle(flags(61, .option, at: 3))
        monitor.handle(flags(61, [], at: 4))
        XCTAssertEqual(outputs(), [.begin, .end])
    }

    func testEscapeTwiceStops() {
        let (monitor, _, escapes) = monitor(.fn)
        monitor.handle(key(53, at: 1))
        XCTAssertEqual(escapes(), 0)
        monitor.handle(key(53, at: 1.2))
        XCTAssertEqual(escapes(), 1)
        monitor.handle(key(53, at: 5))
        XCTAssertEqual(escapes(), 1)
    }

    func testLanguageFollowsTheMac() {
        XCTAssertEqual(VoiceSpeechRecognizer.resolvedLanguage(setting: "auto", preferred: ["zh-Hans-CN", "en-US"]), "zh-CN")
        XCTAssertEqual(VoiceSpeechRecognizer.resolvedLanguage(setting: nil, preferred: ["en-JP", "zh-Hans-JP"]), "en-US")
        XCTAssertEqual(VoiceSpeechRecognizer.resolvedLanguage(setting: "zh-CN", preferred: ["en-US"]), "zh-CN")
        XCTAssertEqual(VoiceSpeechRecognizer.resolvedLanguage(setting: "", preferred: ["zh-Hant-TW"]), "zh-TW")
        XCTAssertEqual(VoiceSpeechRecognizer.resolvedLanguage(setting: "auto", preferred: ["fr-FR"]), "en-US")
    }

    func testThePromptTellsTheAgentItWasSpoken() {
        let prompt = VoiceControlCenter.prompt("把这个表格整理成图表")
        XCTAssertTrue(prompt.hasPrefix("[Voice command] 把这个表格整理成图表"))
        XCTAssertTrue(prompt.contains("one short sentence"))
    }
}
#endif
