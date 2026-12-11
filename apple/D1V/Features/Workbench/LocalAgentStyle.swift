#if os(macOS)
import AppKit
import SwiftUI

/// Colours, symbols and titles for local-agent states, shared by the workbench and tasks page.
enum LocalAgentStyle {
    static func color(_ state: LocalSessionState) -> Color {
        switch state {
        case .running: return WorkbenchTheme.Status.running
        case .waiting: return WorkbenchTheme.Status.waiting
        case .interrupted: return WorkbenchTheme.Status.failure
        case .idle, .archived, .unknown: return WorkbenchTheme.Status.idle
        }
    }

    static func title(_ state: LocalSessionState) -> String {
        switch state {
        case .idle: return String(localized: "Idle")
        case .running: return String(localized: "Running")
        case .waiting: return String(localized: "Needs you")
        case .interrupted: return String(localized: "Interrupted")
        case .archived: return String(localized: "Archived")
        case .unknown: return String(localized: "Unknown")
        }
    }

    static func color(_ state: LocalTaskState) -> Color {
        switch state {
        case .running: return WorkbenchTheme.Status.running
        case .queued, .waiting: return WorkbenchTheme.Status.waiting
        case .succeeded: return WorkbenchTheme.Status.success
        case .failed, .lost: return WorkbenchTheme.Status.failure
        case .stopped, .unknown: return WorkbenchTheme.Status.idle
        }
    }

    static func decisionTitle(_ decision: LocalDecision) -> String {
        switch decision {
        case .allowOnce: return String(localized: "Allowed once")
        case .allowAlways: return String(localized: "Always allowed")
        case .reject: return String(localized: "Rejected")
        case .cancelled: return String(localized: "Cancelled")
        case .unavailable: return String(localized: "Timed out")
        case .unknown: return String(localized: "Answered")
        }
    }

    /// A session's title: the live one, else the one a message or notice carried, else its id.
    static func sessionTitle(_ id: LocalSessionID, session: LocalSessionInfo?, fallback: String?) -> String {
        if let title = session?.title, !title.isEmpty { return title }
        if let fallback, !fallback.isEmpty { return fallback }
        return String(id.prefix(8))
    }

    /// Row title of a `sessions_list` or `session_send` call ("Sent to Fix login").
    static func busTitle(_ call: LocalSessionBusCall, sessionTitle: (LocalSessionID) -> String?) -> String {
        switch call {
        case .list(nil):
            return String(localized: "Listing sessions")
        case .list(let count?):
            return String(localized: "Listed \(count) other sessions")
        case let .send(to, title, delivery, message):
            let name = title ?? sessionTitle(to) ?? (to.isEmpty ? String(localized: "a session") : String(to.prefix(8)))
            switch delivery {
            case .pending:
                return message == nil ? String(localized: "Watching \(name)") : String(localized: "Sending to \(name)")
            case .delivered: return String(localized: "Sent to \(name)")
            case .queued: return String(localized: "Queued for \(name)")
            case .subscribed: return String(localized: "Watching \(name)")
            case .failed:
                return message == nil ? String(localized: "Could not watch \(name)") : String(localized: "Not sent to \(name)")
            }
        }
    }

    /// The line after a bus call's title: the message sent.
    static func busSubject(_ call: LocalSessionBusCall) -> String? {
        if case let .send(_, _, _, message) = call { return message }
        return nil
    }

    static func outcomeTitle(_ outcome: LocalTurnOutcome) -> String {
        switch outcome {
        case .completed: return String(localized: "Turn finished")
        case .interrupted: return String(localized: "Turn interrupted")
        case .failed: return String(localized: "Turn failed")
        case .stepLimit: return String(localized: "Stopped at the step limit")
        case .unknown: return String(localized: "Turn ended")
        }
    }

    static func connectionTitle(_ state: LocalConnectionState) -> String {
        switch state {
        case .idle, .connecting: return String(localized: "Connecting to the local agent…")
        case .connected(let version): return String(localized: "Local agent \(version)")
        case .reconnecting: return String(localized: "Local agent not running. Retrying…")
        case .incompatible: return String(localized: "The local agent is a different version. Update D1V.")
        case .stopped: return String(localized: "Disconnected")
        }
    }

    /// Opens `http://localhost:<port>` in the default browser.
    static func openPort(_ port: UInt16) {
        if let url = URL(string: "http://localhost:\(port)") { NSWorkspace.shared.open(url) }
    }

    /// Pretty-printed JSON for tool arguments.
    static func prettyJSON(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// The session tag: the session's colour and title. Pressing it opens the session.
struct SessionTag: View {
    let session: LocalSessionInfo?
    let sessionId: LocalSessionID
    var action: (() -> Void)?

    var body: some View {
        // The session's emoji leads its title, as in the sidebar; the colour still tells sessions apart.
        TagChip(verbatim: (session?.emoji.map { "\($0) " } ?? "") + TaskBoardModel.sessionTitle(sessionId, session),
                color: WorkbenchTheme.sessionColor(session?.color ?? 11), systemImage: session?.emoji == nil ? "circle.fill" : nil,
                action: action)
            .help(Text("Open this session"))
    }
}

/// The agent tag: `main`, or the subagent's path element (`explore#2`).
struct AgentTag: View {
    let path: [String]

    var body: some View {
        TagChip(verbatim: TaskBoardModel.agentLabel(path), color: WorkbenchTheme.secondaryText,
                systemImage: path.count > 1 ? "person.2" : "person", filled: false)
            .help(Text(verbatim: path.joined(separator: " › ")))
    }
}

/// A unified diff with added and removed lines tinted.
struct UnifiedDiffView: View {
    let diff: String
    var maxHeight: CGFloat = 320

    var body: some View {
        ScrollView([.vertical, .horizontal]) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(diff.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { _, line in
                    Text(verbatim: line.isEmpty ? " " : String(line))
                        .font(WorkbenchTheme.Fonts.mono)
                        .foregroundStyle(color(for: line))
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(background(for: line))
                }
            }
            .textSelection(.enabled)
            .padding(.vertical, 6)
        }
        .frame(maxHeight: maxHeight)
        .background(RoundedRectangle(cornerRadius: WorkbenchTheme.Metrics.cornerRadius).fill(WorkbenchTheme.fill))
    }

    private func color(for line: Substring) -> Color {
        if line.hasPrefix("@@") { return WorkbenchTheme.Status.running }
        if line.hasPrefix("+++") || line.hasPrefix("---") { return WorkbenchTheme.secondaryText }
        return WorkbenchTheme.text
    }

    private func background(for line: Substring) -> Color {
        if line.hasPrefix("+++") || line.hasPrefix("---") { return .clear }
        if line.hasPrefix("+") { return WorkbenchTheme.Status.success.opacity(0.14) }
        if line.hasPrefix("-") { return WorkbenchTheme.Status.failure.opacity(0.14) }
        return .clear
    }
}
#endif
