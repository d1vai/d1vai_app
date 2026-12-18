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

/// Decides, from key events alone, when a hold of the hotkey is "talking".
///
/// - Down starts listening at once, so the first word is not lost.
/// - Any other key while it is down makes it a shortcut (fn+delete, ⌥+letter): cancel.
/// - Up before `minimumHold` is a tap (the system's own globe key action, or a confirmation):
///   cancel and report the tap.
/// - Up after that ends the utterance.
/// - Held longer than `maximumHold`, it ends by itself (a stuck key must not record forever).
public struct VoiceHoldRecognizer: Sendable {
    public enum Output: Equatable, Sendable { case begin, end, cancel, tap }

    public var minimumHold: TimeInterval = 0.28
    public var maximumHold: TimeInterval = 60

    private var downAt: TimeInterval?
    private var cancelled = false

    public init() {}

    public var isHeld: Bool { downAt != nil && !cancelled }

    public mutating func hotkey(down: Bool, at time: TimeInterval) -> Output? {
        if down {
            guard downAt == nil else { return nil }
            downAt = time
            cancelled = false
            return .begin
        }
        guard let start = downAt else { return nil }
        downAt = nil
        if cancelled { return nil }
        return time - start < minimumHold ? .tap : .end
    }

    /// Another key went down (or another modifier changed).
    public mutating func otherKey() -> Output? {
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
    /// A sentence that is a known command wins (a recognizer of the wrong language produces
    /// words, but hardly ever a command); else the clearly more confident one; else the first.
    public static func pick(_ heard: [VoiceHeard], isCommand: (String) -> Bool) -> VoiceHeard? {
        let said = heard.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard let first = said.first else { return nil }
        // Several heard a command (noise can sound like "send"): the one more sure of its words.
        let commands = said.filter { isCommand($0.text) }
        if let command = commands.max(by: { sureness($0) < sureness($1) }) { return command }
        let best = said.max { $0.confidence < $1.confidence } ?? first
        return best.confidence > first.confidence + 0.08 ? best : first
    }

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
        return commands.isEmpty || commands.allSatisfy { $0.confidence > 0 && $0.confidence < doubtful }
    }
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
