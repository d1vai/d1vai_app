#if os(macOS)
import Foundation

/// Spoken words about scheduled tasks, recognized without a model: running one by name, and
/// asking for a new one with a time in it. A new one is only drafted: what it may do is chosen
/// by hand in the form.
public enum VoiceScheduleCommand: Equatable, Sendable {
    case run(id: String, name: String)
    case draft(rule: LocalScheduleRule, prompt: String)

    public static func match(_ transcript: String, names: [(id: String, name: String)]) -> VoiceScheduleCommand? {
        let text = VoiceCommandRouter.simplified(transcript.trimmingCharacters(in: .whitespacesAndNewlines))
            .trimmingCharacters(in: CharacterSet(charactersIn: "。．.！!？?，,"))
        if let command = run(text, names: names) { return command }
        return draft(text)
    }

    private static func run(_ text: String, names: [(id: String, name: String)]) -> VoiceScheduleCommand? {
        let verbs = ["运行一下", "执行一下", "跑一下", "运行", "执行", "run the ", "run "]
        let lower = text.lowercased()
        guard let verb = verbs.first(where: lower.hasPrefix) else { return nil }
        let wanted = key(String(lower.dropFirst(verb.count)))
        guard !wanted.isEmpty else { return nil }
        // The whole name, so "运行测试" stays an ordinary request unless a task is called that.
        let suffixes = ["", "定时任务", "任务", "scheduledtask", "task"]
        return names.first { entry in suffixes.contains { wanted == key(entry.name.lowercased()) + $0 } }
            .map { .run(id: $0.id, name: $0.name) }
    }

    private static func key(_ text: String) -> String {
        String(text.filter { !$0.isWhitespace && !$0.isPunctuation })
    }

    private static func draft(_ text: String) -> VoiceScheduleCommand? {
        var rest = Substring(text)
        for opening in ["帮我", "请", "给我", "新建一个定时任务", "创建一个定时任务", "建一个定时任务", "定时任务", "，", ","] {
            if rest.hasPrefix(opening) { rest = rest.dropFirst(opening.count) }
        }
        let sentence = String(rest)
        if let found = first(#"^每(隔)?\s*([0-9]+|[一二两三四五六七八九十半]+)?\s*(个)?\s*(分钟|小时)"#, in: sentence) {
            let unit = found.groups[3] == "小时" ? 60 : 1
            let minutes: Int
            if found.groups[1] == "半" {
                minutes = unit / 2
            } else {
                minutes = (found.groups[1].isEmpty ? 1 : number(found.groups[1]) ?? 0) * unit
            }
            return finished(.every(minutes: minutes), sentence, after: found.length, valid: minutes >= 5)
        }
        let daily = #"^(每天|每个工作日|工作日|每周([一二三四五六日天]))\s*(早上|早晨|上午|中午|下午|晚上)?\s*([0-9]{1,2}|[零一二两三四五六七八九十]+)\s*(点|:|：)\s*(半|[0-9]{1,2}分?|[零一二三四五六七八九十]+分)?"#
        if let found = first(daily, in: sentence), var hour = number(found.groups[3]) {
            let period = found.groups[2]
            if (period == "下午" || period == "晚上" || period == "中午") && hour < 11 { hour += 12 }
            let tail = found.groups[5]
            let minute = tail == "半" ? 30 : number(tail.replacingOccurrences(of: "分", with: "")) ?? 0
            var weekdays: [Int] = []
            if found.groups[0].contains("工作日") { weekdays = [1, 2, 3, 4, 5] }
            if let day = ["一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "日": 7, "天": 7][found.groups[1]] { weekdays = [day] }
            return finished(.daily(hour: hour, minute: minute, weekdays: weekdays), sentence, after: found.length,
                            valid: hour < 24 && minute < 60)
        }
        let english = #"^(?i:every day|every weekday|daily) at ([0-9]{1,2})(?::([0-9]{2}))?\s*(?i:(am|pm))?"#
        if let found = first(english, in: sentence), var hour = Int(found.groups[0]) {
            if found.groups[2].lowercased() == "pm" && hour < 12 { hour += 12 }
            if found.groups[2].lowercased() == "am" && hour == 12 { hour = 0 }
            let minute = Int(found.groups[1]) ?? 0
            let weekdays = sentence.lowercased().hasPrefix("every weekday") ? [1, 2, 3, 4, 5] : []
            return finished(.daily(hour: hour, minute: minute, weekdays: weekdays), sentence, after: found.length,
                            valid: hour < 24 && minute < 60)
        }
        return nil
    }

    private static func finished(_ rule: LocalScheduleRule, _ sentence: String, after length: Int, valid: Bool) -> VoiceScheduleCommand? {
        let prompt = String(sentence.dropFirst(length))
            .trimmingCharacters(in: CharacterSet(charactersIn: " ，,、的"))
        // A time with nothing to do at it is not a task.
        return valid && prompt.count >= 2 ? .draft(rule: rule, prompt: prompt) : nil
    }

    private static func first(_ pattern: String, in text: String) -> (groups: [String], length: Int)? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let whole = Range(match.range, in: text) else { return nil }
        let groups = (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
        return (groups, text[whole].count)
    }

    /// Digits, or Chinese numbers up to 99.
    static func number(_ text: String) -> Int? {
        if let value = Int(text) { return value }
        let digits: [Character: Int] = ["零": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
        let parts = text.split(separator: "十", omittingEmptySubsequences: false)
        if parts.count == 1 { return text.count == 1 ? text.first.flatMap { digits[$0] } : nil }
        guard parts.count == 2 else { return nil }
        let tens = parts[0].isEmpty ? 1 : parts[0].first.flatMap { digits[$0] }
        let ones = parts[1].isEmpty ? 0 : parts[1].first.flatMap { digits[$0] }
        guard let tens, let ones else { return nil }
        return tens * 10 + ones
    }
}
#endif
