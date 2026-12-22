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

    /// "1m 12s · 13,074 tokens": the turn's duration (a second or more) and its tokens.
    static func turnDetail(duration: LocalMillis?, usage: LocalUsage) -> String? {
        let parts = [
            LocalDurationFormat.shown(duration),
            usage.outputTokens > 0 ? String(localized: "\(Int(usage.inputTokens + usage.outputTokens)) tokens") : nil,
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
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

    /// Why the daemon could not be started, in a sentence.
    static func launchProblemDescription(_ problem: LocalDaemonLauncher.LaunchError) -> String {
        switch problem {
        case .notInstalled:
            return String(localized: "D1V couldn’t find the local agent on this Mac. Install the d1v CLI, then try again.")
        case .exitedEarly(let executable, _) where (executable as NSString).lastPathComponent == "d1v":
            return String(localized: "The d1v CLI at \(executable) is too old to run the local agent. Update the d1v CLI, then try again.")
        case .exitedEarly(let executable, let status):
            return String(localized: "The local agent (\(executable)) stopped while starting (status \(status)). The log has the details.")
        case .spawnFailed(let code):
            return String(localized: "The local agent couldn’t be started (error \(code)).")
        case .socketTimeout:
            return String(localized: "The local agent didn’t answer in time. The log has the details.")
        }
    }

    /// Why the local agent is not connected, once that is more than a start taking its time;
    /// nil while it is still starting.
    static func startFailure(_ problem: LocalDaemonLauncher.LaunchError?, connection: LocalConnectionState) -> String? {
        if let problem { return launchProblemDescription(problem) }
        switch connection {
        case .incompatible: return connectionTitle(connection)
        // It accepts connections but does not complete the handshake.
        case .reconnecting(let attempt) where attempt >= 4: return launchProblemDescription(.socketTimeout)
        default: return nil
        }
    }

    /// Selects the daemon's log in Finder.
    static func revealDaemonLog() {
        let log = LocalDaemonPaths.log()
        if FileManager.default.fileExists(atPath: log.path) {
            NSWorkspace.shared.activateFileViewerSelecting([log])
        } else {
            NSWorkspace.shared.open(log.deletingLastPathComponent().deletingLastPathComponent())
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

/// What the workbench shows while the local agent is not connected: a quiet, native animation
/// while it starts (after a short delay, so a fast start shows nothing), or why it could not start.
struct LocalAgentConnectingView: View {
    let store: LocalAgentStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Becomes true a moment after the view appears, so a start that takes a few hundred
    /// milliseconds does not flash a placeholder.
    @State private var visible = false

    private var failure: String? { LocalAgentStyle.startFailure(store.launchProblem, connection: store.connection) }

    var body: some View {
        Group {
            if let failure {
                ContentUnavailableView {
                    Label("The Local Agent Couldn’t Start", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: failure)
                } actions: {
                    HStack {
                        Button("Try Again") { store.retryLaunch() }
                            .buttonStyle(.borderedProminent)
                        Button("Show Log") { LocalAgentStyle.revealDaemonLog() }
                    }
                }
                .transition(.opacity)
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "laptopcomputer")
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(.secondary)
                        // Core Animation drives SF Symbol effects; nothing is redrawn per frame.
                        .symbolEffect(.pulse.wholeSymbol, options: .repeating, isActive: !reduceMotion)
                    Text("Starting the local agent…")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Text("Sessions run in the local agent on this Mac.")
                        .font(.subheadline)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(visible ? 1 : 0)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: failure)
        .onAppear {
            withAnimation(.easeOut(duration: 0.25).delay(0.3)) { visible = true }
        }
    }
}

/// The sidebar's line while the local agent is not connected.
struct LocalAgentConnectingRow: View {
    let store: LocalAgentStore

    var body: some View {
        if let failure = LocalAgentStyle.startFailure(store.launchProblem, connection: store.connection) {
            VStack(alignment: .leading, spacing: 6) {
                Label("Local agent couldn’t start", systemImage: "exclamationmark.triangle")
                Button("Try Again") { store.retryLaunch() }.controlSize(.small)
            }
            .help(Text(verbatim: failure))
        } else {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Starting the local agent…")
            }
        }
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
