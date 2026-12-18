import Foundation

/// What voice control heard and did, one line per event, kept on this Mac only.
///
/// The system log forgets these lines within minutes, so a sentence that was misheard
/// yesterday could not be looked up. No sound is stored, only the words; the oldest lines
/// are dropped past `limit`.
public struct VoiceHistory: Sendable {
    public let file: URL
    public let limit: Int

    public init(file: URL, limit: Int = 500) {
        self.file = file
        self.limit = limit
    }

    /// `~/Library/Application Support/<bundle id>/voice-history.tsv`
    public static var standard: VoiceHistory? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let folder = base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "ai.d1v.d1vaiapp", isDirectory: true)
        return VoiceHistory(file: folder.appendingPathComponent("voice-history.tsv"))
    }

    /// One line: time, source ("mic" or "test"), kind, then the fields.
    public static func line(at date: Date, source: String, kind: String, fields: [String]) -> String {
        let clean = { (text: String) in text.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ") }
        return ([ISO8601DateFormatter().string(from: date), source, kind] + fields).map(clean).joined(separator: "\t")
    }

    public func add(_ line: String) {
        let manager = FileManager.default
        try? manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var lines = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        lines.append(line)
        if lines.count > limit { lines.removeFirst(lines.count - limit) }
        try? (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    }
}
