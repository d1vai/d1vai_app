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
        monitor.start(hotkey: hotkey, listening: false)
        addTeardownBlock { @MainActor in monitor.stop() }
        return (monitor, { outputs }, { escapes })
    }

    func testHoldingFnTalks() {
        let (monitor, outputs, _) = monitor(.fn)
        monitor.handle(flags(63, .function, at: 10))
        monitor.handle(flags(63, [], at: 11.5))
        XCTAssertEqual(outputs(), [.begin(.dictation), .end])
    }

    /// The stuck-key timer runs while the key is held; it must not disturb a normal long hold.
    func testALongHoldSurvivesTheTimer() async throws {
        let (monitor, outputs, _) = monitor(.fn)
        let now = ProcessInfo.processInfo.systemUptime
        monitor.handle(flags(63, .function, at: now))
        try await Task.sleep(for: .milliseconds(2_300))
        XCTAssertEqual(outputs(), [.begin(.dictation)])
        monitor.handle(flags(63, [], at: ProcessInfo.processInfo.systemUptime))
        XCTAssertEqual(outputs(), [.begin(.dictation), .end])
    }

    func testTappingFnIsATap() {
        let (monitor, outputs, _) = monitor(.fn)
        monitor.handle(flags(63, .function, at: 10))
        monitor.handle(flags(63, [], at: 10.12))
        XCTAssertEqual(outputs(), [.begin(.dictation), .tap])
    }

    func testFnWithAnotherKeyIsAShortcut() {
        let (monitor, outputs, _) = monitor(.fn)
        monitor.handle(flags(63, .function, at: 10))
        monitor.handle(key(51, at: 10.4, modifiers: .function))
        monitor.handle(flags(63, [], at: 11))
        XCTAssertEqual(outputs(), [.begin(.dictation), .cancel])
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
        XCTAssertEqual(outputs(), [.begin(.dictation), .cancel])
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
        XCTAssertEqual(outputs(), [.begin(.dictation), .end])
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

    func testAClickIsPassedOnAndThePillKnowsItsPlace() throws {
        let (monitor, outputs, _) = monitor(.fn)
        var clicks = 0
        monitor.onMouseDown = { _ in clicks += 1 }
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 1, windowNumber: 0, context: nil,
                                                     eventNumber: 0, clickCount: 1, pressure: 1))
        monitor.handle(flags(63, .function, at: 1))
        monitor.handle(click)
        XCTAssertEqual(clicks, 1)
        // The click does not end the hold.
        XCTAssertEqual(outputs(), [.begin(.dictation)])

        let hud = VoiceHUDController()
        XCTAssertFalse(hud.contains(.zero), "nothing is shown yet")
        hud.show(.listening, transcript: "")
        defer { hud.hide() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let frame = try XCTUnwrap(hud.frame)
        XCTAssertTrue(hud.contains(CGPoint(x: frame.midX, y: frame.midY)))
        XCTAssertFalse(hud.contains(CGPoint(x: frame.maxX + 40, y: frame.midY)))
    }

    func testTheCaptionSettlesWhatTheRecognizerStopsChanging() {
        var caption = VoiceCaption()
        caption.feed("open")
        XCTAssertEqual(caption.settled, "")
        XCTAssertEqual(caption.draft, "open")
        caption.feed("open the calc")
        XCTAssertEqual(caption.settled, "open")
        XCTAssertEqual(caption.draft, " the calc")
        // A revised end: only what both agree on stays, back to a whole word.
        caption.feed("open the calculator")
        XCTAssertEqual(caption.settled, "open the ")
        XCTAssertEqual(caption.draft, "calculator")
        caption.feed("open the calendar")
        XCTAssertEqual(caption.settled, "open the ")
        XCTAssertEqual(caption.draft, "calendar")
        XCTAssertEqual(caption.text, "open the calendar")
        caption.finish("Open the calendar")
        XCTAssertEqual(caption.settled, "Open the calendar")
        XCTAssertEqual(caption.draft, "")
        // Chinese has no spaces: every shared character settles.
        caption.reset()
        caption.feed("打开计")
        caption.feed("打开计算器")
        XCTAssertEqual(caption.settled, "打开计")
        XCTAssertEqual(caption.draft, "算器")
    }

    func testADoubtedSingleWordIsNotRunAndADoubtedCommandIsShown() {
        func heard(_ text: String, _ confidence: Double, _ language: String = "en-US") -> VoiceHeard {
            VoiceHeard(language: language, text: text, confidence: confidence)
        }
        XCTAssertTrue(VoiceLanguageChoice.isTooDoubtfulToRun(heard("Mute", 0.01)))
        XCTAssertTrue(VoiceLanguageChoice.isTooDoubtfulToRun(heard("Send", 0.29)))
        XCTAssertFalse(VoiceLanguageChoice.isTooDoubtfulToRun(heard("Mute", 0.64)))
        XCTAssertFalse(VoiceLanguageChoice.isTooDoubtfulToRun(heard("Volume up", 0.17)))
        XCTAssertTrue(VoiceLanguageChoice.isTooDoubtfulToRun(heard("New tab", 0.04)))
        XCTAssertFalse(VoiceLanguageChoice.isTooDoubtfulToRun(heard("静音", 0.02, "zh-CN")))
        XCTAssertFalse(VoiceLanguageChoice.isTooDoubtfulToRun(heard("Mute", 0)))
        XCTAssertTrue(VoiceLanguageChoice.isUnsure(heard("Mute", 0.64)))
        XCTAssertFalse(VoiceLanguageChoice.isUnsure(heard("Paste", 0.98)))
        XCTAssertFalse(VoiceLanguageChoice.isUnsure(heard("静音", 0.02, "zh-CN")))
    }

    func testATalkKeyChangedFromOutsideIsFollowedAndFnDoesNotEndItsHold() {
        let (monitor, outputs, _) = monitor(.fn)
        var announced: VoiceHotkey?
        monitor.currentHotkey = { .rightOption }
        monitor.onHotkeyChanged = { announced = $0 }
        // A router turns the user's fn into right Option: fn goes down, then the routed key.
        monitor.handle(flags(63, .function, at: 5))
        XCTAssertEqual(announced, .rightOption)
        XCTAssertEqual(outputs(), [])
        monitor.handle(flags(61, .option, at: 5.16))
        monitor.handle(flags(63, .option, at: 7))
        monitor.handle(flags(61, [], at: 7.1))
        XCTAssertEqual(outputs().first, .begin(.dictation))
        XCTAssertFalse(outputs().contains(.cancel))
        XCTAssertEqual(outputs().last, .end)
    }

    func testALongDictationKeepsWhatWasSaidBeforeTheRecognizerStartedOver() {
        var joiner = VoiceTranscriptJoiner()
        for partial in ["现在", "现在我按住", "现在我按住说话的时候", "先在我按住说话的时候字幕会闪"] { joiner.feed(partial) }
        XCTAssertEqual(joiner.text, "先在我按住说话的时候字幕会闪", "a revision replaces")
        for partial in ["并且", "并且内容多的时候", "并且内容多的时候会被截断"] { joiner.feed(partial) }
        XCTAssertEqual(joiner.text, "先在我按住说话的时候字幕会闪，并且内容多的时候会被截断")
        var english = VoiceTranscriptJoiner()
        for partial in ["Hello", "Hello world this is", "Hello world this is a long sentence", "and", "and then more"] { english.feed(partial) }
        XCTAssertEqual(english.text, "Hello world this is a long sentence and then more")
        // A short sentence that is corrected is not a restart.
        var short = VoiceTranscriptJoiner()
        for partial in ["Coffee", "Copy"] { short.feed(partial) }
        XCTAssertEqual(short.text, "Copy")
    }

    func testEscapeIsReportedAndAHoldCanBeCancelledFromOutside() {
        let (monitor, outputs, _) = monitor(.fn)
        var escapes = 0
        monitor.onEscape = { escapes += 1 }
        monitor.handle(key(53, at: 1))
        XCTAssertEqual(escapes, 1)
        monitor.handle(flags(63, .function, at: 5))
        monitor.cancelHold()
        monitor.handle(flags(63, [], at: 7))
        XCTAssertEqual(outputs(), [.begin(.dictation), .cancel])
    }

    func testAutoListensInTheFirstTwoLanguagesOffered() {
        XCTAssertEqual(VoiceSpeechRecognizer.resolvedLanguages(setting: "auto", preferred: ["en-JP", "zh-Hant-JP", "zh-Hans-JP"]), ["en-US", "zh-CN"])
        XCTAssertEqual(VoiceSpeechRecognizer.resolvedLanguages(setting: "auto", preferred: ["zh-Hant-TW", "en-US", "ja-JP"]), ["zh-TW", "en-US"])
        XCTAssertEqual(VoiceSpeechRecognizer.resolvedLanguages(setting: "auto", preferred: ["zh-Hans-CN", "en-US"]), ["zh-CN", "en-US"])
        XCTAssertEqual(VoiceSpeechRecognizer.resolvedLanguages(setting: "auto", preferred: ["fr-FR", "zh-Hans-CN"]), ["zh-CN"])
        XCTAssertEqual(VoiceSpeechRecognizer.resolvedLanguages(setting: "auto", preferred: ["fr-FR"]), ["en-US"])
        XCTAssertEqual(VoiceSpeechRecognizer.resolvedLanguages(setting: "ja-JP", preferred: ["en-US"]), ["ja-JP"])
    }

    func testTheLanguageThatHeardACommandWins() {
        let commands: Set<String> = ["打开微信", "new tab"]
        let isCommand: (String) -> Bool = { commands.contains($0) }
        let english = VoiceHeard(language: "en-US", text: "Dark eye, we sheen", confidence: 0.41)
        let chinese = VoiceHeard(language: "zh-CN", text: "打开微信", confidence: 0.9)
        XCTAssertEqual(VoiceLanguageChoice.pick([english, chinese], isCommand: isCommand), chinese)
        // Noise that sounds like a command loses to the command said clearly.
        let noise = VoiceHeard(language: "en-US", text: "new tab", confidence: 0.05)
        XCTAssertEqual(VoiceLanguageChoice.pick([noise, chinese], isCommand: isCommand), chinese)
        XCTAssertTrue(VoiceLanguageChoice.needsSecondOpinion([noise], isCommand: isCommand))
        XCTAssertTrue(VoiceLanguageChoice.needsSecondOpinion([english], isCommand: isCommand))
        XCTAssertFalse(VoiceLanguageChoice.needsSecondOpinion([chinese], isCommand: isCommand))
        XCTAssertFalse(VoiceLanguageChoice.needsSecondOpinion([VoiceHeard(language: "en-US", text: "What is 2+2 answer in one word", confidence: 0.98)], isCommand: isCommand))
        XCTAssertTrue(VoiceLanguageChoice.needsSecondOpinion([VoiceHeard(language: "en-US", text: "Coffee", confidence: 0.94)], isCommand: isCommand))
        // A command still being recognized (no confidence yet) is not doubted.
        XCTAssertFalse(VoiceLanguageChoice.needsSecondOpinion([VoiceHeard(language: "en-US", text: "new tab", confidence: 0)], isCommand: isCommand))
        // No command: the clearly more confident one.
        let request = VoiceHeard(language: "zh-CN", text: "帮我整理这个表格", confidence: 0.88)
        XCTAssertEqual(VoiceLanguageChoice.pick([english, request], isCommand: isCommand), request)
        // Close: the first language.
        let close = VoiceHeard(language: "zh-CN", text: "牛踏步", confidence: 0.45)
        XCTAssertEqual(VoiceLanguageChoice.pick([english, close], isCommand: isCommand), english)
        // Silence in one of them.
        XCTAssertEqual(VoiceLanguageChoice.pick([VoiceHeard(language: "en-US", text: " ", confidence: 0), chinese], isCommand: isCommand), chinese)
        XCTAssertNil(VoiceLanguageChoice.pick([], isCommand: isCommand))
    }

    func testThePromptTellsTheAgentItWasSpoken() {
        let prompt = VoiceControlCenter.prompt("把这个表格整理成图表")
        XCTAssertTrue(prompt.hasPrefix("[Voice command] 把这个表格整理成图表"))
        XCTAssertTrue(prompt.contains("one short sentence"))
    }

    func testADictationsLanguageIsToldFromHowEnglishHeardItsStart() {
        let both = ["en-US", "zh-CN"]
        let heard = { (text: String, confidence: Double) in VoiceHeard(language: "en-US", text: text, confidence: confidence) }
        // Measured on recordings: English 0.89–0.96, Chinese bent into English 0.00–0.45.
        XCTAssertEqual(VoiceLanguageChoice.spoken(english: heard("Please take a look at the current", 0.89), languages: both), "en-US")
        XCTAssertEqual(VoiceLanguageChoice.spoken(english: heard("Since I was an F", 0.45), languages: both), "zh-CN")
        XCTAssertEqual(VoiceLanguageChoice.spoken(english: heard("Jiggle", 0.07), languages: both), "zh-CN")
        // One clear word is too little to call it English; nothing heard decides nothing.
        XCTAssertEqual(VoiceLanguageChoice.spoken(english: heard("Good", 0.9), languages: both), "zh-CN")
        XCTAssertNil(VoiceLanguageChoice.spoken(english: heard("", 0), languages: both))
        XCTAssertNil(VoiceLanguageChoice.spoken(english: nil, languages: both))
        XCTAssertNil(VoiceLanguageChoice.spoken(english: heard("Please take a look", 0.9), languages: ["en-US"]))
    }

    func testTheHistoryKeepsOneLinePerEventAndDropsTheOldest() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("voice-history.tsv")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let history = VoiceHistory(file: file, limit: 3)
        for index in 1...5 {
            history.add(VoiceHistory.line(at: Date(timeIntervalSince1970: 0), source: "mic", kind: "heard", fields: ["line\t\(index)", "两行\n文字"]))
        }
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines.first, "1970-01-01T00:00:00Z\tmic\theard\tline 3\t两行 文字")
        XCTAssertEqual(lines.last?.split(separator: "\t").count, 5)
    }

    func testPiecesOfADictationAreJoinedWithASpaceOnlyWhereTheScriptHasSpaces() {
        guard #available(macOS 26.0, *) else { return }
        XCTAssertEqual(VoiceAnalyzerStream.join("", " Please take a look"), "Please take a look")
        XCTAssertEqual(VoiceAnalyzerStream.join("Please take a look", " at the page "), "Please take a look at the page")
        XCTAssertEqual(VoiceAnalyzerStream.join("帮我看看这个页面，", "然后提交"), "帮我看看这个页面，然后提交")
        XCTAssertEqual(VoiceAnalyzerStream.join("部署到", "Vercel"), "部署到Vercel")
        XCTAssertEqual(VoiceAnalyzerStream.join("First part.", ""), "First part.")
    }

    func testEnglishWordsFromTheChineseRecognizerAreHeardAgainInEnglish() {
        let isCommand: (String) -> Bool = { ["open the free", "open safari", "打开 safari"].contains($0.lowercased()) }
        let bent = VoiceHeard(language: "zh-CN", text: "Open the free", confidence: 0.79)
        XCTAssertTrue(VoiceLanguageChoice.needsSecondOpinion([bent], isCommand: isCommand))
        let english = VoiceHeard(language: "en-US", text: "Open Safari", confidence: 0.6)
        XCTAssertEqual(VoiceLanguageChoice.pick([bent, english], isCommand: isCommand)?.text, "Open Safari")
        // A Chinese command, with or without an app's name in it, is not doubted.
        XCTAssertFalse(VoiceLanguageChoice.needsSecondOpinion([VoiceHeard(language: "zh-CN", text: "打开 Safari", confidence: 0.9)], isCommand: isCommand))
        // Nothing better in English: the first hearing still runs.
        XCTAssertEqual(VoiceLanguageChoice.pick([bent, VoiceHeard(language: "en-US", text: "Hope and so far", confidence: 0.3)], isCommand: isCommand)?.text, "Open the free")
    }
}
#endif
