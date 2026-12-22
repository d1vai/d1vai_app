#if os(macOS)
import Foundation

/// The answer of one finished turn: which rows belong to it and what it said, for the actions
/// under an answer (copy, read aloud, fork from here).
public enum LocalTurnAnswer {
    /// For each row, the `seq` of the `turnFinished` row that ends its turn; nil for the user's
    /// own messages, for rows of a turn that is still running and for rows outside any turn.
    public static func endSeqs(for items: [LocalTranscriptItem]) -> [UInt64?] {
        var result = [UInt64?](repeating: nil, count: items.count)
        var end: UInt64?
        for index in items.indices.reversed() {
            switch items[index].kind {
            case .turnFinished:
                end = items[index].seq
                result[index] = end
            case .message(let source, _) where source != .system:
                // What the turn was asked: above it is the previous turn, or nothing.
                end = nil
            case .compacted, .filesRestored:
                end = nil
            default:
                result[index] = end
            }
        }
        return result
    }

    /// The `turnFinished` row of the turn the message at `seq` started; nil while that turn runs.
    public static func endSeq(afterMessage seq: UInt64, in items: [LocalTranscriptItem]) -> UInt64? {
        guard let index = items.firstIndex(where: { $0.seq == seq }) else { return nil }
        for item in items[(index + 1)...] {
            switch item.kind {
            case .turnFinished where !item.isFromSubagent: return item.seq
            default: continue
            }
        }
        return nil
    }

    /// What the main agent wrote in the turn that ends at `endSeq`, paragraphs in order.
    public static func text(endingAt endSeq: UInt64, in items: [LocalTranscriptItem]) -> String {
        guard let endIndex = items.firstIndex(where: { $0.seq == endSeq }),
              case .turnFinished(let turnId, _, _, _) = items[endIndex].kind else { return "" }
        return items[..<endIndex].compactMap { item -> String? in
            guard !item.isFromSubagent, case .assistant(turnId, let text) = item.kind else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        .joined(separator: "\n\n")
    }

    /// `text` without Markdown marks, for reading aloud: no code blocks, tables rules, emphasis
    /// or link targets.
    public static func spoken(_ text: String) -> String {
        var lines: [String] = []
        var inCode = false
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { inCode.toggle(); continue }
            if inCode { continue }
            // A table's rule line.
            if !line.isEmpty, line.allSatisfy({ "|-: ".contains($0) }) { continue }
            lines.append(line)
        }
        var out = lines.joined(separator: "\n")
        // [title](target) reads as its title.
        out = out.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        out = out.replacingOccurrences(of: #"(?m)^(#{1,6}|>|[-*+])\s+"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"[*_`~|]+"#, with: " ", options: .regularExpression)
        out = out.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
#endif
