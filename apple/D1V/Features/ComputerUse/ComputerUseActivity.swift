#if os(macOS)
import AppKit
import Observation

/// What the agent is doing in other apps, for the people watching: the transcript card (one
/// picture of the first step, the action in progress, Stop) and the halo around the window being
/// operated. Fed by `ComputerUseProvider`; nothing here touches the apps.
@MainActor
@Observable
final class ComputerUseActivityCenter {
    static let shared = ComputerUseActivityCenter()

    /// One stretch of work in one app during one turn.
    struct Run: Identifiable, Equatable {
        let id = UUID()
        let sessionId: LocalSessionID
        let appName: String
        let bundleId: String?
        let pid: pid_t
        let startedAt: Date
        var lastAt: Date
        /// The window as the first step found it. Never refreshed: the card is not a live view.
        var firstShot: NSImage?
        var label: String
        var steps: Int
        var windowID: CGWindowID?
        var isActive = true
        var isWaiting = false
        /// A step the user has to allow; the card, the pill and a notification offer it.
        var confirmation: Confirmation?
        /// A permission is missing; the card offers to open System Settings.
        var missingPermission: ComputerUsePermission?

        static func == (lhs: Run, rhs: Run) -> Bool {
            lhs.id == rhs.id && lhs.lastAt == rhs.lastAt && lhs.label == rhs.label && lhs.steps == rhs.steps
                && lhs.isActive == rhs.isActive && lhs.isWaiting == rhs.isWaiting && lhs.windowID == rhs.windowID
                && (lhs.firstShot == nil) == (rhs.firstShot == nil) && lhs.missingPermission == rhs.missingPermission
                && lhs.confirmation == rhs.confirmation
        }
    }

    /// One question: may the agent do this, once? It lapses at `deadline`, before the daemon
    /// gives up on the call, so an answer can never set off an action nobody waits for.
    struct Confirmation: Identifiable, Equatable {
        let id = UUID()
        let runId: UUID
        let appName: String
        let action: String
        let deadline: Date

        /// The id its notification carries in place of a daemon approval's.
        var approvalId: String { Self.prefix + id.uuidString }
        static let prefix = "computer-use."
    }

    private(set) var runs: [LocalSessionID: [Run]] = [:]
    @ObservationIgnored private let overlay = ComputerUseOverlayController()
    @ObservationIgnored private static let runsPerSession = 20
    @ObservationIgnored private var waiting: [UUID: (confirmation: Confirmation, answer: CheckedContinuation<Bool, Never>)] = [:]

    private init() {
        overlay.onStop = { [weak self] sessionId in self?.stop(sessionId) }
        overlay.onOpen = { sessionId in SystemIntegrationCenter.shared.openSession(sessionId) }
    }

    /// Records a step; starts a run when the app changed or the last run ended. Returns whether
    /// the run is new (the caller then takes its first picture).
    @discardableResult
    func step(session: LocalSessionID, appName: String, bundleId: String?, pid: pid_t, label: String,
              windowID: CGWindowID?, counts: Bool = true) -> (id: UUID, isNew: Bool) {
        var list = runs[session] ?? []
        if var last = list.last, last.isActive, last.pid == pid {
            last.label = label
            last.lastAt = Date()
            if counts { last.steps += 1 }
            if let windowID { last.windowID = windowID }
            last.missingPermission = nil
            list[list.count - 1] = last
            runs[session] = list
            syncOverlay()
            return (last.id, false)
        }
        for index in list.indices where list[index].isActive { list[index].isActive = false }
        let run = Run(sessionId: session, appName: appName, bundleId: bundleId, pid: pid, startedAt: Date(), lastAt: Date(),
                      label: label, steps: counts ? 1 : 0, windowID: windowID)
        list.append(run)
        if list.count > Self.runsPerSession { list.removeFirst(list.count - Self.runsPerSession) }
        runs[session] = list
        syncOverlay()
        return (run.id, true)
    }

    func active(_ id: UUID) -> Bool {
        runs.values.contains { $0.last?.id == id && $0.last?.isActive == true }
    }

    // MARK: Confirmations

    /// Asks the user to allow one action. False when they decline, the turn ends or time runs out.
    func confirm(_ action: String, run id: UUID, within limit: Duration) async -> Bool {
        guard limit > .zero, let run = activeRuns.first(where: { $0.id == id }), waiting[id] == nil else { return false }
        let confirmation = Confirmation(runId: id, appName: run.appName, action: String(action.prefix(240)),
                                        deadline: Date().addingTimeInterval(limit / .seconds(1)))
        let lapse = Task { [weak self] in
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled else { return }
            self?.answer(confirmation.id, allow: false)
        }
        defer { lapse.cancel() }
        SystemIntegrationCenter.shared.announce(confirmation, sessionId: run.sessionId)
        return await withCheckedContinuation { continuation in
            waiting[id] = (confirmation, continuation)
            update(run: id) { $0.confirmation = confirmation }
            syncOverlay()
        }
    }

    /// The user's answer. Late or repeated answers do nothing.
    func answer(_ confirmationId: UUID, allow: Bool) {
        guard let entry = waiting.first(where: { $0.value.confirmation.id == confirmationId }) else { return }
        waiting[entry.key] = nil
        update(run: entry.key) { $0.confirmation = nil }
        syncOverlay()
        SystemIntegrationCenter.shared.withdraw(entry.value.confirmation)
        entry.value.answer.resume(returning: allow && Date() < entry.value.confirmation.deadline)
    }

    /// An answer given on the notification.
    func answer(approvalId: String, allow: Bool) {
        guard let id = UUID(uuidString: String(approvalId.dropFirst(Confirmation.prefix.count))) else { return }
        answer(id, allow: allow)
    }

    func indicate(_ id: UUID, _ point: CGPoint, _ typing: Bool) {
        overlay.indicate(id, point, typing)
    }

    func setFirstShot(_ image: NSImage, run id: UUID) {
        update(run: id) { if $0.firstShot == nil { $0.firstShot = image } }
    }

    func setWindow(_ windowID: CGWindowID?, run id: UUID) {
        guard let windowID else { return }
        update(run: id) { $0.windowID = windowID }
        syncOverlay()
    }

    func setLabel(_ label: String, run id: UUID) {
        update(run: id) { $0.label = label }
        overlay.refreshLabels(activeRuns)
    }

    func permissionMissing(_ permission: ComputerUsePermission, session: LocalSessionID, appName: String) {
        var list = runs[session] ?? []
        if let index = list.indices.last, list[index].isActive {
            list[index].missingPermission = permission
        } else {
            var run = Run(sessionId: session, appName: appName, bundleId: nil, pid: 0, startedAt: Date(), lastAt: Date(),
                          label: "", steps: 0)
            run.missingPermission = permission
            list.append(run)
        }
        runs[session] = list
    }

    /// The daemon's view of a session: waiting on the user shows ✋, an ended turn ends the runs.
    func sessionChanged(_ session: LocalSessionInfo) {
        guard var list = runs[session.id], list.contains(where: \.isActive) else { return }
        let waiting = session.state == .waiting
        let active = session.state == .running || waiting
        var changed = false
        for index in list.indices where list[index].isActive {
            if !active {
                list[index].isActive = false
                list[index].isWaiting = false
                changed = true
            } else if list[index].isWaiting != waiting {
                list[index].isWaiting = waiting
                changed = true
            }
        }
        guard changed else { return }
        runs[session.id] = list
        syncOverlay()
    }

    /// Ends every run (the provider went away).
    func endAll() {
        for (session, list) in runs {
            runs[session] = list.map { var run = $0; run.isActive = false; run.isWaiting = false; return run }
        }
        syncOverlay()
    }

    func stop(_ sessionId: LocalSessionID) {
        SystemIntegrationCenter.shared.environment?.localAgent.interrupt(sessionId)
        if var list = runs[sessionId] {
            for index in list.indices { list[index].isActive = false }
            runs[sessionId] = list
        }
        syncOverlay()
    }

    /// The run a transcript group shows: the one that started while the group's steps ran.
    func run(for session: LocalSessionID, from start: Date, to end: Date) -> Run? {
        runs[session]?.last { $0.startedAt >= start.addingTimeInterval(-2) && $0.startedAt <= end.addingTimeInterval(2) }
    }

    var activeRuns: [Run] { runs.values.flatMap { $0.filter(\.isActive) } }

    private func update(run id: UUID, _ change: (inout Run) -> Void) {
        for (session, list) in runs {
            guard let index = list.firstIndex(where: { $0.id == id }) else { continue }
            var copy = list
            change(&copy[index])
            if copy[index] != list[index] || copy[index].firstShot !== list[index].firstShot { runs[session] = copy }
            return
        }
    }

    private func syncOverlay() {
        // A run that ended takes its open question with it.
        let ended = waiting.values.map(\.confirmation).filter { !active($0.runId) }
        for confirmation in ended { answer(confirmation.id, allow: false) }
        overlay.sync(activeRuns)
    }
}

/// A macOS permission computer use needs.
enum ComputerUsePermission: String, Equatable, Sendable {
    case accessibility
    case screenRecording

    var isGranted: Bool {
        switch self {
        case .accessibility: return ComputerUseDriver.hasAccessibility
        case .screenRecording: return ComputerUseDriver.hasScreenRecording
        }
    }

    /// Asks the system (shows its prompt the first time) and opens the right Settings pane.
    func request() {
        switch self {
        case .accessibility:
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            if !AXIsProcessTrustedWithOptions(options) {
                open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
            }
        case .screenRecording:
            if !CGRequestScreenCaptureAccess() {
                open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
            }
        }
    }

    private func open(_ address: String) {
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }
}
#endif
