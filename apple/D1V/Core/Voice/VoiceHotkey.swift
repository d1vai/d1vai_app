#if os(macOS)
import Foundation

/// The key held to talk.
public enum VoiceHotkey: String, CaseIterable, Sendable, Identifiable {
    case fn
    case rightOption
    case rightCommand

    public var id: String { rawValue }

    /// Virtual key code of the modifier (kVK_Function, kVK_RightOption, kVK_RightCommand).
    public var keyCode: UInt16 {
        switch self {
        case .fn: return 63
        case .rightOption: return 61
        case .rightCommand: return 54
        }
    }

    public var symbol: String {
        switch self {
        case .fn: return "fn"
        case .rightOption: return "right ⌥"
        case .rightCommand: return "right ⌘"
        }
    }
}

/// What a press of the talk key is for.
public enum VoiceMode: String, Equatable, Sendable {
    /// Hold: the words are typed where the cursor is.
    case dictation
    /// Tap, then hold within a second: the words are a command for the Mac.
    case control
}

/// Reads the talk key:
/// - hold it: dictation, until it is let go;
/// - tap it, then hold it within `armWindow`: a voice command;
/// - tap it three times quickly: hands-free voice control on (or off);
/// - a single tap also confirms what is waiting for a yes.
///
/// A press starts listening at once (`begin`), since only its end tells a tap from a hold; a
/// tap then cancels what it began.
public struct VoiceHoldRecognizer: Sendable {
    public enum Output: Equatable, Sendable { case begin(VoiceMode), end, cancel, tap, tripleTap }

    public var minimumHold: TimeInterval = 0.28
    public var maximumHold: TimeInterval = 120
    /// A hold this soon after a tap is a command.
    public var armWindow: TimeInterval = 1.0
    /// Taps this close together count as one run.
    public var tapGap: TimeInterval = 0.5

    private var downAt: TimeInterval?
    private var cancelled = false
    private var lastTapUp: TimeInterval?
    private var taps = 0

    public init() {}

    public var isHeld: Bool { downAt != nil && !cancelled }

    public mutating func hotkey(down: Bool, at time: TimeInterval) -> Output? {
        if down {
            guard downAt == nil else { return nil }
            downAt = time
            cancelled = false
            let armed = lastTapUp.map { time - $0 <= armWindow } ?? false
            return .begin(armed ? .control : .dictation)
        }
        guard let start = downAt else { return nil }
        downAt = nil
        if cancelled { return nil }
        guard time - start < minimumHold else {
            lastTapUp = nil
            taps = 0
            return .end
        }
        let continues = lastTapUp.map { start - $0 <= tapGap } ?? false
        taps = continues ? taps + 1 : 1
        lastTapUp = time
        if taps >= 3 {
            taps = 0
            lastTapUp = nil
            return .tripleTap
        }
        return .tap
    }

    /// Another key went down (or another modifier changed).
    public mutating func otherKey() -> Output? {
        lastTapUp = nil
        taps = 0
        guard downAt != nil, !cancelled else { return nil }
        cancelled = true
        return .cancel
    }

    /// Called now and then while held.
    public mutating func tick(at time: TimeInterval) -> Output? {
        guard let start = downAt, !cancelled, time - start > maximumHold else { return nil }
        downAt = nil
        return .end
    }
}

/// Two presses of Escape close together stop the voice agent.
public struct VoiceDoubleEscape: Sendable {
    public var window: TimeInterval = 0.45
    private var last: TimeInterval?

    public init() {}

    public mutating func escape(at time: TimeInterval) -> Bool {
        if let last, time - last <= window {
            self.last = nil
            return true
        }
        last = time
        return false
    }
}

/// What one language's recognizer heard.
public struct VoiceHeard: Equatable, Sendable {
    public var language: String
    public var text: String
    /// Mean confidence of the words, 0…1; 0 until the recognizer reports one.
    public var confidence: Double

    public init(language: String, text: String, confidence: Double) {
        self.language = language
        self.text = text
        self.confidence = confidence
    }
}

/// Picks between the languages that listened to the same sentence, without asking a model.
public enum VoiceLanguageChoice {
    /// A single English word the recognizer hardly believes itself ("Mute" at 0.01 for a
    /// mumbled "new tab", "Send" for noise) is not run: measured on degraded recordings, such
    /// hearings are wrong far more often than right. Chinese hearings carry no usable
    /// confidence (near zero even when right) and longer sentences are rarely wrong commands.
    public static func isTooDoubtfulToRun(_ heard: VoiceHeard) -> Bool {
        guard heard.language.hasPrefix("en"), heard.confidence > 0, heard.confidence < doubtful else { return false }
        // Several words the recognizer gives next to nothing for ("New tab" at 0.04 for "next
        // tab" across a room) were wrong every time in the recorded sets, and never right.
        if heard.confidence < 0.1 { return true }
        return heard.text.split(whereSeparator: { $0 == " " }).count == 1
    }

    /// Heard, but not clearly: the command runs and the pill says what was done.
    public static func isUnsure(_ heard: VoiceHeard) -> Bool {
        heard.language.hasPrefix("en") && heard.confidence < 0.8
    }

    /// A sentence that is a known command wins (a recognizer of the wrong language produces
    /// words, but hardly ever a command); else the clearly more confident one; else the first.
    public static func pick(_ heard: [VoiceHeard], isCommand: (String) -> Bool) -> VoiceHeard? {
        let said = heard.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard let first = said.first else { return nil }
        // Several heard a command (noise can sound like "send"): the one more sure of its words.
        let commands = said.filter { isCommand($0.text) }
        // English words are the English recognizer's to judge when it heard a command too.
        let native = commands.filter { !isForeignEnglish($0) }
        if let command = (native.isEmpty ? commands : native).max(by: { sureness($0) < sureness($1) }) { return command }
        let best = said.max { $0.confidence < $1.confidence } ?? first
        return best.confidence > first.confidence + 0.08 ? best : first
    }

    /// Which language a dictation is in, from how the English recognizer heard its first
    /// seconds: clear English with several words is English; doubted words are another
    /// language bent into English. nil when there is nothing to go by yet.
    public static func spoken(english: VoiceHeard?, languages: [String]) -> String? {
        guard let english, let other = languages.first(where: { !$0.hasPrefix("en") }),
              languages.contains(english.language) else { return nil }
        let words = english.text.split(whereSeparator: { $0 == " " }).count
        guard words > 0, english.confidence > 0 else { return nil }
        return english.confidence >= spokenEnglish && words >= 2 ? english.language : other
    }

    /// From here up the first seconds of a dictation were English.
    public static let spokenEnglish = 0.6

    /// Below this a sentence may be another language's words bent into this one.
    public static let doubtful = 0.4
    /// From here up the words are almost certainly what was said.
    public static let sure = 0.85

    /// Confidence, with "not reported yet" (0) in the middle.
    static func sureness(_ heard: VoiceHeard) -> Double { heard.confidence > 0 ? heard.confidence : 0.5 }

    /// Whether the other languages should hear the sentence too: nothing was a command, or the
    /// command rests on words the recognizer itself doubts.
    public static func needsSecondOpinion(_ heard: [VoiceHeard], isCommand: (String) -> Bool) -> Bool {
        let commands = heard.filter { isCommand($0.text) }
        // A request for the agent heard clearly is in the right language already.
        if commands.isEmpty, heard.contains(where: { $0.confidence >= sure && $0.text.split(separator: " ").count >= 3 }) { return false }
        if commands.isEmpty || commands.allSatisfy({ $0.confidence > 0 && $0.confidence < doubtful }) { return true }
        // English words written down by another language's recognizer ("open Safari" comes out
        // of the Chinese one as "Open the free", which is an app too): English should hear it.
        return commands.allSatisfy { isForeignEnglish($0) }
    }

    /// Latin-script words from a recognizer that is not listening for English.
    static func isForeignEnglish(_ heard: VoiceHeard) -> Bool {
        guard !heard.language.hasPrefix("en") else { return false }
        let letters = heard.text.unicodeScalars.filter { $0.properties.isAlphabetic }
        return !letters.isEmpty && letters.allSatisfy { $0.isASCII }
    }
}

/// Splits what the recognizer has heard so far into the words it has stopped changing and the
/// words it may still revise, so the caption can show the second lighter.
///
/// A recognizer rewrites the end of its sentence as more sound arrives. What two results in a
/// row agree on (up to a word boundary) is settled; the rest is a draft.
/// Keeps a long dictation whole. After a pause the recognizer may start its transcript over
/// and report only what was said since; what it had before is kept in front of it.
public struct VoiceTranscriptJoiner: Equatable, Sendable {
    public private(set) var kept = ""
    public private(set) var current = ""

    public init() {}

    public var text: String {
        guard !kept.isEmpty else { return current }
        guard !current.isEmpty else { return kept }
        // Scripts written with spaces need one between the two parts.
        let spaced = { (c: Character?) in c.map { $0.isASCII && ($0.isLetter || $0.isNumber) } ?? false }
        if spaced(kept.last) && spaced(current.first) { return kept + " " + current }
        // The pause was a comma: Chinese text gets one where the two parts meet.
        let han = { (c: Character?) in c?.unicodeScalars.first.map { (0x4E00...0x9FFF).contains($0.value) } ?? false }
        return han(kept.last) && han(current.first) ? kept + "，" + current : kept + current
    }

    public mutating func feed(_ fresh: String) {
        if Self.isRestart(from: current, to: fresh) {
            kept = text
        }
        current = fresh
    }

    /// A revision keeps the beginning or the length; a restart is short and begins differently.
    static func isRestart(from old: String, to fresh: String) -> Bool {
        guard old.count >= 6, !fresh.isEmpty, fresh.count * 2 <= old.count else { return false }
        let shared = zip(old.lowercased(), fresh.lowercased()).prefix { $0 == $1 }.count
        return shared < min(2, fresh.count)
    }
}

public struct VoiceCaption: Equatable, Sendable {
    public private(set) var settled = ""
    public private(set) var draft = ""
    private var previous = ""

    public init() {}

    public var text: String { settled + draft }

    public mutating func feed(_ text: String) {
        let shared = zip(previous, text).prefix { $0 == $1 }.count
        var cut = shared
        // Inside a word written with spaces, step back to its start: half a word is not settled.
        if cut < text.count {
            let characters = Array(text)
            let spaced = { (c: Character) in c.isASCII && (c.isLetter || c.isNumber || c == "'") }
            while cut > 0, spaced(characters[cut - 1]), spaced(characters[cut]) { cut -= 1 }
        }
        settled = String(text.prefix(cut))
        draft = String(text.dropFirst(cut))
        previous = text
    }

    /// The sentence is over: all of it stands.
    public mutating func finish(_ text: String) {
        settled = text
        draft = ""
        previous = text
    }

    public mutating func reset() { self = VoiceCaption() }
}

/// What must be confirmed by the user before it runs, even though they said it: speech is
/// misheard now and then, and these cannot be taken back.
public enum VoiceSafety {
    private static let words = ["delete", "remove", "trash", "erase", "send", "submit", "purchase", "buy", "pay", "checkout", "publish", "post",
                                "confirm", "approve", "allow", "grant", "revoke", "format", "reset", "sign out", "log out", "uninstall", "empty",
                                "删除", "移除", "清空", "抹掉", "发送", "提交", "购买", "支付", "付款", "下单", "发布", "确认", "允许", "授权", "批准",
                                "格式化", "重置", "退出登录", "注销", "卸载", "废纸篓", "转账", "同意"]

    public static func isDestructive(label: String) -> Bool {
        let lowered = label.lowercased()
        return words.contains { lowered.contains($0) }
    }

    /// The question to ask before `step`, or nil when it just runs.
    public static func confirmation(for step: VoiceStep) -> String? {
        switch step {
        case .click(let label) where isDestructive(label: label): return label
        case .quitApp(let app): return app.name
        case .key("cmd+q", _), .key("cmd+option+escape", _): return "Quit"
        default: return nil
        }
    }
}
#endif
