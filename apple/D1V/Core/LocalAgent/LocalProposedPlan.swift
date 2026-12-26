import Foundation

/// The plan in an agent's reply while its session plans: the lines between `<proposed_plan>` and
/// `</proposed_plan>`, each tag on a line of its own.
public struct LocalProposedPlan: Equatable, Sendable {
    public static let open = "<proposed_plan>"
    public static let close = "</proposed_plan>"

    /// What the reply says before and after the plan; empty when nothing.
    public var before: String
    public var plan: String
    public var after: String

    /// nil for a reply without a complete plan.
    public init?(_ text: String) {
        guard text.contains(Self.close) else { return nil }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        func isTag(_ line: Substring, _ tag: String) -> Bool { line.trimmingCharacters(in: .whitespaces) == tag }
        guard let last = lines.lastIndex(where: { isTag($0, Self.close) }),
              let first = lines[..<last].firstIndex(where: { isTag($0, Self.open) }) else { return nil }
        func joined(_ part: ArraySlice<Substring>) -> String {
            part.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        plan = joined(lines[(first + 1)..<last])
        guard !plan.isEmpty else { return nil }
        before = joined(lines[..<first])
        after = joined(lines[(last + 1)...])
    }

    /// The text without the tag lines, also while the plan is still being written.
    public static func plain(_ text: String) -> String {
        guard text.contains("proposed_plan>") else { return text }
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { ![open, close].contains($0.trimmingCharacters(in: .whitespaces)) }
            .joined(separator: "\n")
    }
}

/// The daemon is older than planning.
struct LocalPlanningUnsupported: LocalizedError {
    var errorDescription: String? {
        #if os(iOS)
        String(localized: "The local agent on the computer is too old to plan. Update D1V there to use it.")
        #else
        String(localized: "The local agent on this Mac is too old to plan. Update D1V to use it.")
        #endif
    }
}

extension LocalSessionInfo {
    /// The permission mode an approved plan is carried out with.
    public var presetAfterPlan: LocalPermissionPreset { preset == .readOnly ? .ask : preset }
}

extension LocalTranscriptItem {
    /// The plan this row proposes.
    public var proposedPlan: LocalProposedPlan? {
        guard !isFromSubagent, case .assistant(_, let text) = kind else { return nil }
        return LocalProposedPlan(text)
    }
}

extension Array where Element == LocalTranscriptItem {
    /// The row with the plan that waits for the user's answer: nothing was said to the agent since.
    public var openPlanSeq: UInt64? {
        for item in reversed() where !item.isFromSubagent {
            if case .message(let source, _) = item.kind, source != .system { return nil }
            if item.proposedPlan != nil { return item.seq }
        }
        return nil
    }
}
