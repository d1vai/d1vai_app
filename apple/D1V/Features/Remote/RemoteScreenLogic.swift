import Foundation
import LocalAuthentication
import Observation

// What the Computers screens of the iPhone and iPad decide, kept apart from the views so it can be
// tested on any platform. The wording and symbols follow the Mac workbench.

// MARK: - Computers

enum RemoteComputerText {
    /// The device symbol, from the computer's name where it says which Mac it is.
    static func symbol(name: String, platform: String) -> String {
        guard platform == "macos" else { return "pc" }
        let lower = name.lowercased()
        if lower.contains("macbook") { return "laptopcomputer" }
        if lower.contains("mac mini") || lower.contains("macmini") { return "macmini" }
        if lower.contains("studio") { return "macstudio" }
        return "desktopcomputer"
    }

    static func presence(_ computer: RemoteComputer) -> String {
        computer.isOnline ? String(localized: "Online") : String(localized: "Offline")
    }

    /// "Allowed · Control", "Needs approval", with "Last seen …" for a computer that is away,
    /// and "Paused by your plan" before all of them.
    static func detail(_ computer: RemoteComputer, now: Date = Date()) -> String {
        if computer.isPaused { return String(localized: "Paused by your plan") }
        let access = computer.access.map { String(localized: "Allowed · \(title($0))") } ?? String(localized: "Needs approval")
        guard !computer.isOnline, let seen = computer.lastSeenAt else { return access }
        let when = seen.formatted(.relative(presentation: .named))
        return String(localized: "Last seen \(when)")
    }

    /// How many computers the plan covers; nil unless the limit is enforced.
    static func coverage(_ limit: RemoteHostLimit?) -> String? {
        guard let limit, limit.enforced, let count = limit.maxComputers else { return nil }
        return count == 1 ? String(localized: "Your plan covers 1 cloud computer.")
            : String(localized: "Your plan covers \(count) cloud computers.")
    }

    static func pausedMessage(_ limit: RemoteHostLimit?) -> String {
        let choice = String(localized: "Use this computer in place of another one, or upgrade your plan.")
        return coverage(limit).map { $0 + " " + choice } ?? choice
    }

    static func title(_ access: RemoteAccess) -> String {
        switch access {
        case .view: String(localized: "View Only")
        // Its own key: "Control" alone already names the keyboard key.
        case .control: String(localized: "remote.access.control", defaultValue: "Control")
        case .full: String(localized: "Full Control")
        }
    }

    static func explanation(_ access: RemoteAccess) -> String {
        let what = switch access {
        case .view: String(localized: "You can view this Mac’s sessions.")
        case .control: String(localized: "You can control this Mac.")
        case .full: String(localized: "You have full control of this Mac.")
        }
        return what + " " + String(localized: "Change it on the Mac under Settings > Cloud Computer.")
    }
}

// MARK: - Sessions

struct RemoteSessionSection: Identifiable, Equatable {
    /// "" for the sessions waiting for an answer, else the project folder.
    var id: String
    var sessions: [LocalSessionInfo]

    var needsAnswer: Bool { id.isEmpty }
    var title: String { needsAnswer ? String(localized: "Needs your answer") : (id as NSString).lastPathComponent }
}

enum RemoteSessionList {
    /// The sessions waiting for an answer first, then by project folder; folders and sessions
    /// newest first.
    static func sections(_ sessions: [LocalSessionInfo], search: String = "",
                         pending: Set<LocalSessionID> = []) -> [RemoteSessionSection] {
        let terms = search.lowercased().split(whereSeparator: \.isWhitespace)
        let found = sessions.filter { session in
            let text = "\(session.title) \((session.folder as NSString).lastPathComponent) \(session.branch ?? "")".lowercased()
            return terms.allSatisfy { text.contains($0) }
        }.sorted { $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id < $1.id }
        let waiting = found.filter { $0.state == .waiting || pending.contains($0.id) }
        var sections = waiting.isEmpty ? [] : [RemoteSessionSection(id: "", sessions: waiting)]
        let taken = Set(waiting.map(\.id))
        var folders: [String] = []
        var byFolder: [String: [LocalSessionInfo]] = [:]
        for session in found where !taken.contains(session.id) {
            if byFolder[session.folder] == nil { folders.append(session.folder) }
            byFolder[session.folder, default: []].append(session)
        }
        sections += folders.map { RemoteSessionSection(id: $0, sessions: byFolder[$0] ?? []) }
        return sections
    }
}

/// How a session stands, as a row says it.
enum RemoteSessionStatus: Equatable {
    case running, waiting, done, interrupted, fresh

    init(_ session: LocalSessionInfo, hasPending: Bool = false) {
        if hasPending { self = .waiting; return }
        switch session.state {
        case .running: self = .running
        case .waiting: self = .waiting
        case .interrupted: self = .interrupted
        case .idle, .archived, .unknown: self = session.lastSeq == 0 ? .fresh : .done
        }
    }

    var title: String {
        switch self {
        case .running: String(localized: "Running")
        case .waiting: String(localized: "Needs you")
        case .done: String(localized: "Done")
        case .interrupted: String(localized: "Interrupted")
        case .fresh: String(localized: "New")
        }
    }

    var symbol: String {
        switch self {
        case .running: "circle.dotted.circle"
        case .waiting: "hand.raised.fill"
        case .done: "checkmark.circle"
        case .interrupted: "exclamationmark.circle"
        case .fresh: "circle"
        }
    }
}

// MARK: - Connection bar

struct RemoteConnectionBarModel: Equatable {
    var message: String
    /// A spinner rather than a warning symbol: it is being retried by itself.
    var isWorking: Bool
    var canRetry: Bool

    /// Nil while connected.
    init?(_ state: RemoteConnectionState) {
        guard let message = state.message else { return nil }
        self.message = message
        switch state {
        case .connecting, .suspended:
            isWorking = true
            canRetry = false
        case .reconnecting:
            isWorking = true
            canRetry = true
        case .computerOffline, .failed, .turnedOff, .paused:
            isWorking = false
            canRetry = true
        case .connected, .accessRemoved, .signedOut:
            isWorking = false
            canRetry = false
        }
    }
}

// MARK: - Permission modes

struct RemotePermissionOption: Identifiable, Equatable {
    var preset: LocalPermissionPreset
    /// Why it cannot be chosen; nil when it can.
    var reason: String?
    var id: LocalPermissionPreset { preset }

    static func all(reason: (LocalPermissionPreset) -> String?) -> [RemotePermissionOption] {
        LocalPermissionPreset.offered.map { RemotePermissionOption(preset: $0, reason: reason($0)) }
    }

    static func title(_ preset: LocalPermissionPreset) -> String {
        switch preset {
        case .readOnly: String(localized: "Read Only")
        case .ask: String(localized: "Ask")
        case .acceptEdits: String(localized: "Accept Edits")
        case .fullAccess: String(localized: "Bypass Permissions")
        case .unknown: String(localized: "Custom")
        }
    }

    static func detail(_ preset: LocalPermissionPreset) -> String {
        switch preset {
        case .readOnly: String(localized: "Reads and searches; never edits files or runs commands that change things.")
        case .ask: String(localized: "Asks before editing files or running commands.")
        case .acceptEdits: String(localized: "Edits files without asking; asks before running commands.")
        case .fullAccess: String(localized: "Edits files and runs commands without asking.")
        case .unknown: String(localized: "A mode this app does not know.")
        }
    }

    static func symbol(_ preset: LocalPermissionPreset) -> String {
        switch preset {
        case .readOnly: "eye"
        case .ask: "hand.raised"
        case .acceptEdits: "pencil.line"
        case .fullAccess: "exclamationmark.shield"
        case .unknown: "questionmark.circle"
        }
    }
}

// MARK: - Bypass Permissions

/// The owner check of this device.
protocol RemoteOwnerAuthenticating: Sendable {
    /// False when the device has no passcode.
    var canAuthenticate: Bool { get }
    func authenticate(reason: String) async -> Bool
}

struct DeviceRemoteOwner: RemoteOwnerAuthenticating {
    var canAuthenticate: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) }

    func authenticate(reason: String) async -> Bool {
        (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
}

enum RemoteBypassGate: Equatable {
    /// No passcode on this device.
    case refused
    case cancelled
    /// The owner is here: ask for confirmation, then switch.
    case confirm

    /// Asked every time Bypass Permissions is chosen; nothing is remembered.
    static func check(_ owner: any RemoteOwnerAuthenticating) async -> RemoteBypassGate {
        guard owner.canAuthenticate else { return .refused }
        let ok = await owner.authenticate(reason: String(localized: "turn on Bypass Permissions on your computer"))
        return ok ? .confirm : .cancelled
    }
}

// MARK: - Drafts

/// What is typed and not sent, per session, while the app runs.
@MainActor
@Observable
final class RemoteDrafts {
    private var texts: [String: String] = [:]

    subscript(key: String) -> String {
        get { texts[key] ?? "" }
        set { texts[key] = newValue.isEmpty ? nil : newValue }
    }

    /// Takes the draft and hands it to `send`. When that fails the text comes back, before
    /// whatever was typed meanwhile. Returns the failure.
    @discardableResult
    func submit(_ key: String, send: (String) async throws -> Void) async -> String? {
        let original = self[key]
        let text = original.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        self[key] = ""
        do {
            try await send(text)
            return nil
        } catch {
            restore(original, to: key)
            return LocalAgentStore.message(for: error)
        }
    }

    func restore(_ text: String, to key: String) {
        self[key] = self[key].isEmpty ? text : text + "\n" + self[key]
    }
}

// MARK: - Approval and question card

struct RemoteApprovalCardModel: Equatable {
    var entry: LocalApprovalEntry
    /// How many more wait behind this one.
    var more: Int
    /// It can only be answered at the computer.
    var localOnly: Bool
    var canAnswer: Bool
    /// Why the answer buttons are disabled.
    var disabledReason: String?
    var showsAlwaysAllow: Bool

    /// The oldest pending approval.
    init?(pending: [LocalApprovalEntry], approveReason: String?, mayAlwaysAllow: Bool) {
        guard let first = pending.first else { return nil }
        entry = first
        more = pending.count - 1
        localOnly = first.approval.localOnly
        canAnswer = !localOnly && approveReason == nil
        disabledReason = localOnly ? nil : approveReason
        showsAlwaysAllow = canAnswer && mayAlwaysAllow && first.approval.grantPattern != nil
    }
}

/// The question a finished turn ends with, offered above the composer.
struct RemoteQuestion: Equatable {
    var ask: String
    var actions: [String]

    init?(_ wrapUp: LocalWrapUp?, state: LocalSessionState?) {
        guard state == .idle, let ask = wrapUp?.ask, let actions = wrapUp?.actions, !actions.isEmpty else { return nil }
        self.ask = ask
        self.actions = actions
    }
}

// MARK: - Plan

/// The buttons for the plan that waits for the user's answer.
struct RemotePlanActionsModel: Equatable {
    /// The permission mode the plan would be carried out with.
    var mode: LocalPermissionPreset
    /// Why the buttons are disabled; nil when they may be used.
    var disabledReason: String?

    /// Nil unless the session plans, rests and nothing was said since its latest plan.
    init?(session: LocalSessionInfo?, items: @autoclosure () -> [LocalTranscriptItem], running: Bool,
          sendReason: String?, settingsReason: String?) {
        guard let session, session.plan, session.state == .idle, !running, items().openPlanSeq != nil else { return nil }
        mode = session.presetAfterPlan
        disabledReason = sendReason ?? settingsReason
    }
}

/// The one card above the composer: an approval first, then an open plan, then a question.
enum RemotePinnedCard: Equatable {
    case approval(RemoteApprovalCardModel)
    case plan(RemotePlanActionsModel)
    case question(RemoteQuestion)

    init?(approval: RemoteApprovalCardModel?, plan: RemotePlanActionsModel?, question: RemoteQuestion?) {
        if let approval {
            self = .approval(approval)
        } else if let plan {
            self = .plan(plan)
        } else if let question {
            self = .question(question)
        } else {
            return nil
        }
    }
}

// MARK: - Slash commands

enum RemoteSlash {
    /// The command name being typed: the text starts with "/" and has no space yet.
    static func query(_ text: String) -> String? {
        guard text.hasPrefix("/"), !text.contains(where: \.isWhitespace) else { return nil }
        return String(text.dropFirst()).lowercased()
    }

    static func matches(_ commands: [LocalCustomCommand], query: String) -> [LocalCustomCommand] {
        commands.filter { query.isEmpty || $0.name.lowercased().contains(query) }
    }

    /// The custom command `text` calls and its arguments, nil when it calls none.
    static func call(_ text: String, commands: [LocalCustomCommand]) -> (name: String, arguments: String)? {
        guard text.hasPrefix("/") else { return nil }
        let parts = text.dropFirst().split(maxSplits: 1, omittingEmptySubsequences: false, whereSeparator: \.isWhitespace)
        guard let name = parts.first.map(String.init), commands.contains(where: { $0.name == name }) else { return nil }
        return (name, parts.count > 1 ? String(parts[1]) : "")
    }
}

// MARK: - Models

enum RemoteModels {
    static func providerName(_ provider: LocalModelProvider) -> String {
        provider.isPAI ? "D1V · PAI" : provider.name
    }

    /// Providers with the models that match every word of `query`; empty ones are left out.
    static func filtered(_ providers: [LocalModelProvider], query: String) -> [LocalModelProvider] {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace)
        return providers.compactMap { provider in
            var provider = provider
            provider.models = provider.models.filter { model in
                let text = "\(provider.name) \(provider.id ?? "") \(model.displayName) \(model.id)".lowercased()
                return terms.allSatisfy { text.contains($0) }
            }
            return provider.models.isEmpty ? nil : provider
        }
    }

    static func model(_ choice: LocalModelChoice?, in catalog: LocalModelsListResult?) -> LocalModelInfo? {
        guard let choice else { return nil }
        return catalog?.provider(choice.provider)?.model(choice.model)
    }

    /// "kimi-k2.6 · Medium", as on the Mac's chip.
    static func title(_ choice: LocalModelChoice?, in catalog: LocalModelsListResult?) -> String {
        var name = choice?.model ?? ""
        if name.isEmpty { name = catalog?.default?.model ?? "" }
        if name.isEmpty { return String(localized: "Default Model") }
        guard let info = model(choice, in: catalog) else { return name }
        guard let effort = choice?.effort, info.supportsEffort else { return info.displayName }
        return "\(info.displayName) · \(effort.title)"
    }
}

// MARK: - Transcript

/// Which rows are drawn: the latest ones, and more as the reader scrolls up. Held by the first
/// row drawn, so rows added at either end never move it.
struct RemoteTranscriptWindow {
    static let batch = 30
    private var first: UInt64?

    func start(in ids: [UInt64]) -> Int {
        // Ids go up. Earlier rows can join the first one, which then has a lower id.
        first.flatMap { first in ids.lastIndex { $0 <= first } } ?? max(0, ids.count - Self.batch)
    }

    /// Holds the first row drawn now.
    mutating func pin(in ids: [UInt64]) {
        let start = start(in: ids)
        first = ids.indices.contains(start) ? ids[start] : nil
    }

    mutating func extend(in ids: [UInt64]) {
        let start = max(0, start(in: ids) - Self.batch)
        first = ids.indices.contains(start) ? ids[start] : nil
    }
}

/// Where the list should be after its content changed.
enum RemoteScrollRule {
    /// Within this of the end the reader is "at the end".
    static let followDistance: CGFloat = 48

    static func distanceFromEnd(offset: CGFloat, contentHeight: CGFloat, viewport: CGFloat, bottomInset: CGFloat) -> CGFloat {
        contentHeight + bottomInset - offset - viewport
    }

    static func endOffset(contentHeight: CGFloat, viewport: CGFloat, topInset: CGFloat, bottomInset: CGFloat) -> CGFloat {
        max(-topInset, contentHeight + bottomInset - viewport)
    }

    /// The offset to move to, nil to stay. Following keeps the end in view; otherwise only rows
    /// put in front move the offset, so what is being read stays where it is.
    static func offset(current: CGFloat, following: Bool, prepended: Bool, oldHeight: CGFloat, newHeight: CGFloat,
                       viewport: CGFloat, topInset: CGFloat, bottomInset: CGFloat) -> CGFloat? {
        if following { return endOffset(contentHeight: newHeight, viewport: viewport, topInset: topInset, bottomInset: bottomInset) }
        return prepended ? current + (newHeight - oldHeight) : nil
    }
}

enum RemoteTurnText {
    static func outcome(_ outcome: LocalTurnOutcome) -> String {
        switch outcome {
        case .completed: String(localized: "Turn finished")
        case .interrupted: String(localized: "Turn interrupted")
        case .failed: String(localized: "Turn failed")
        case .stepLimit: String(localized: "Stopped at the step limit")
        case .unknown: String(localized: "Turn ended")
        }
    }

    static func decision(_ decision: LocalDecision) -> String {
        switch decision {
        case .allowOnce: String(localized: "Allowed once")
        case .allowAlways: String(localized: "Always allowed")
        case .reject: String(localized: "Rejected")
        case .cancelled: String(localized: "Cancelled")
        case .unavailable: String(localized: "Timed out")
        case .unknown: String(localized: "Answered")
        }
    }

    static func edit(_ call: LocalToolCallEntry) -> String {
        let name = call.path.flatMap { $0.isEmpty ? nil : ($0 as NSString).lastPathComponent } ?? String(localized: "files")
        return call.isRunning ? String(localized: "Editing \(name)") : String(localized: "Edited \(name)")
    }

    /// The title of a tool call shown on its own row.
    static func tool(_ call: LocalToolCallEntry) -> String {
        if case .send(_, let title, _, _)? = call.sessionBus {
            return String(localized: "Sent to \(title ?? String(localized: "a session"))")
        }
        let name = call.name ?? String(localized: "a tool")
        return call.isRunning ? String(localized: "Running \(name)…") : String(localized: "Used \(name)")
    }
}
