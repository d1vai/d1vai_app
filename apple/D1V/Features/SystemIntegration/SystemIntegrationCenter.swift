#if os(macOS)
import AppKit
import Observation
import SwiftUI

/// Connects the local workbench to the system: menu bar extra, Dock, notifications, Spotlight,
/// App Intents and the on-device titler. Does nothing in builds without the local workbench.
///
/// Watches `LocalAgentStore` through Observation, copies a `SystemSnapshot` out of it (at most a
/// few times a second) and hands that to the pure models in `Core/LocalAgent/System`.
@MainActor
@Observable
final class SystemIntegrationCenter {
    static let shared = SystemIntegrationCenter()

    /// The latest snapshot; the menu bar extra draws from it.
    private(set) var snapshot = SystemSnapshot(isConnected: false)
    /// Built from `snapshot` when it changes, not on every read by the menu bar views.
    private(set) var menuBar = MenuBarModel.make(SystemSnapshot(isConnected: false))

    @ObservationIgnored private(set) weak var environment: AppEnvironment?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var refreshPending = false
    /// The snapshot notifications were last decided against.
    @ObservationIgnored private var notified: SystemSnapshot?
    /// Notifications are held back until this time after connecting: what is there already is not news.
    @ObservationIgnored private var quietUntil = ContinuousClock.now
    @ObservationIgnored private var wasConnected = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var dockBadge: String?
    /// Sessions last handed to Spotlight; nil forces the next update.
    @ObservationIgnored private var spotlightSessions: [LocalSessionInfo]?
    @ObservationIgnored let notifications = SystemNotificationController()
    @ObservationIgnored let spotlight = SpotlightIndexer()
    @ObservationIgnored let titler = SessionTitleProvider()
    @ObservationIgnored let computer = ComputerUseProvider()
    /// Opens the main window when it was closed; set by a view that has `openWindow`.
    @ObservationIgnored var openMainWindowAction: (() -> Void)?

    /// True in the build that offers the local workbench.
    var isEnabled: Bool { LocalWorkbench.isAvailable }

    private init() {}

    /// Called once at launch with the app's environment.
    func attach(_ environment: AppEnvironment) {
        self.environment = environment
        guard isEnabled, !started else { return }
        started = true
        SystemIntegrationSettings.register()
        BypassSystemAccess.shared.start()
        notifications.install()
        notifications.onResponse = { [weak self] response in self?.handle(response) }
        store?.schedules.onFinished = { [weak self] outcome in self?.announce(outcome) }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.notifications.resetAuthorizationCache()
                self?.settingsChanged()
            }
        })
        settingsChanged()
        VoiceControlCenter.shared.attach(environment)
        refresh()
    }

    // MARK: Observation

    /// Re-reads the store and applies what changed. Also re-arms the observation.
    private func refresh() {
        let next = withObservationTracking {
            makeSnapshot()
        } onChange: { [weak self] in
            Task { @MainActor in self?.scheduleRefresh() }
        }
        apply(next)
    }

    private func scheduleRefresh() {
        guard !refreshPending else { return }
        refreshPending = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            refreshPending = false
            refresh()
        }
    }

    private func makeSnapshot() -> SystemSnapshot {
        guard let environment, environment.canUseLocalWorkbench else { return SystemSnapshot(isConnected: false) }
        let store = environment.localAgent
        // Attach to a daemon that is already running; the main window and the workbench start one.
        store.connect(launchDaemon: false)
        return store.systemSnapshot
    }

    private func apply(_ next: SystemSnapshot) {
        let previous = snapshot
        if next != previous {
            snapshot = next
            let model = MenuBarModel.make(next)
            if model != menuBar { menuBar = model }
        }

        let badge = DockModel.badgeLabel(next)
        if badge != dockBadge {
            dockBadge = badge
            NSApp?.dockTile.badgeLabel = badge
        }

        if next.isConnected, !wasConnected { quietUntil = .now + .seconds(3) }
        wasConnected = next.isConnected
        if ContinuousClock.now < quietUntil {
            notified = next
            scheduleRefresh()
        } else {
            let scheduled = store?.schedules.sessions ?? []
            notifications.post(SystemNotificationPolicy.requests(from: notified, to: next, context: notificationContext)
                // A scheduled run announces itself, with what was refused.
                .filter { $0.kind != .turnFinished || !scheduled.contains($0.payload.sessionId) })
            notifications.remove(SystemNotificationPolicy.resolvedApprovalIdentifiers(from: notified, to: next))
            notified = next
        }

        if next.isConnected, SystemIntegrationSettings.bool(SystemIntegrationSettings.spotlight), next.sessions != spotlightSessions {
            spotlightSessions = next.sessions
            spotlight.update(next.sessions)
        }
    }

    private var notificationContext: SystemNotificationContext {
        var visible: LocalSessionID?
        // WorkbenchScenes hook: once sessions open in their own windows, the visible session is
        // the one of the key window rather than the main window's selection.
        if let environment, environment.router.selection == .workbench {
            visible = environment.localAgent.selectedSessionId
        }
        return SystemNotificationContext(appIsActive: NSApp?.isActive ?? false, visibleSessionId: visible,
                                         enabled: SystemIntegrationSettings.bool(SystemIntegrationSettings.notifications))
    }

    /// A question of computer use, answerable on the notification while D1V is out of sight.
    func announce(_ confirmation: ComputerUseActivityCenter.Confirmation, sessionId: LocalSessionID) {
        guard isEnabled, SystemNotificationPolicy.shouldNotify(.approval, sessionId: sessionId, context: notificationContext) else { return }
        notifications.post([SystemNotificationRequest(
            identifier: SystemNotificationPolicy.approvalIdentifier(confirmation.approvalId),
            payload: SystemNotificationPayload(kind: .approval, sessionId: sessionId, approvalId: confirmation.approvalId),
            title: String(localized: "Allow this action once?"), subtitle: confirmation.appName, body: confirmation.action)])
    }

    func withdraw(_ confirmation: ComputerUseActivityCenter.Confirmation) {
        notifications.remove([SystemNotificationPolicy.approvalIdentifier(confirmation.approvalId)])
    }

    /// A device asking to use this Mac, while D1V is not in front (in front, the sheet is enough).
    func announce(_ request: LocalRemoteRequest) {
        guard isEnabled, !(NSApp?.isActive ?? false), notificationContext.enabled else { return }
        notifications.post([Self.notification(for: request)])
    }

    static func notification(for request: LocalRemoteRequest) -> SystemNotificationRequest {
        SystemNotificationRequest(
            identifier: "remote.\(request.id)",
            payload: SystemNotificationPayload(kind: .remoteRequest, sessionId: "remote", approvalId: request.id),
            title: String(localized: "Cloud Computer"), subtitle: nil,
            body: String(localized: "“\(request.name)” wants to control this Mac"))
    }

    func withdrawRemoteRequest(_ requestId: String) {
        notifications.remove(["remote.\(requestId)"])
    }

    func openRemoteRequest(_ requestId: String) {
        store?.remote.show(requestId)
        showMainWindow()
    }

    /// Applies the settings: titler on or off, Spotlight cleared when turned off.
    func settingsChanged() {
        guard isEnabled else { return }
        titler.update(enabled: SystemIntegrationSettings.bool(SystemIntegrationSettings.onDeviceTitles))
        computer.update(enabled: SystemIntegrationSettings.bool(SystemIntegrationSettings.computerUse))
        if !SystemIntegrationSettings.bool(SystemIntegrationSettings.spotlight) {
            spotlightSessions = nil
            spotlight.removeAll()
        } else if snapshot.isConnected {
            spotlightSessions = snapshot.sessions
            spotlight.update(snapshot.sessions)
        }
    }

    // MARK: Actions

    private var store: LocalAgentStore? {
        guard isEnabled, let environment else { return nil }
        return environment.localAgent
    }

    /// Brings D1V forward with the main window showing.
    func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.canBecomeMain && !($0 is NSPanel) }) {
            window.makeKeyAndOrderFront(nil)
        } else if let openMainWindowAction {
            openMainWindowAction()
        } else {
            AppDelegate.openMainWindow()
        }
    }

    /// Shows a session in the workbench.
    func openSession(_ sessionId: LocalSessionID) {
        guard let environment, let store else { return }
        // WorkbenchScenes hook: open the session in its own window here (`openWindow(value:)`)
        // once the per-session scene exists; until then it is selected in the main window.
        NewSessionCenter.shared.dismiss()
        store.selectedSessionId = sessionId
        environment.router.open(.workbench)
        showMainWindow()
    }

    func openWorkbench() {
        environment?.router.open(.workbench)
        showMainWindow()
    }

    func showBackgroundTasks() {
        environment?.router.open(.tasks)
        showMainWindow()
    }

    /// Shows the New Session page (⌘N), switched to `folder` when one is given.
    func newSession(folder: URL? = nil) {
        guard isEnabled, let environment else { return }
        environment.localAgent.connect(launchDaemon: true)
        NewSessionCenter.shared.present(folder: folder)
        environment.router.open(.workbench)
        showMainWindow()
    }

    enum StartError: Error { case unavailable, notConnected }

    /// Starts a session in `folder` (starting the daemon if needed), sends `prompt` and shows it.
    func startSession(in folder: URL, prompt: String?) async throws {
        guard let environment, let store else { throw StartError.unavailable }
        environment.router.open(.workbench)
        showMainWindow()
        guard await store.waitUntilConnected(launchDaemon: true) else { throw StartError.notConnected }
        let before = store.selectedSessionId
        await store.createSession(in: folder)
        guard let sessionId = store.selectedSessionId, sessionId != before else { return }
        if let prompt { store.send(prompt, to: sessionId) }
        openSession(sessionId)
    }

    /// A folder dropped on the Dock icon or opened with "Open With" opens the New Session page
    /// in that folder. Other URLs are left to `AppEnvironment.handle(url:)`.
    func open(url: URL) {
        guard isEnabled, url.isFileURL, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return }
        newSession(folder: url)
    }

    func stopTask(_ taskId: LocalTaskID) {
        store?.stopTask(taskId)
    }

    /// Stops every active task of a session; returns how many were running.
    @discardableResult
    func stopAllTasks(of sessionId: LocalSessionID) -> Int {
        guard let store else { return 0 }
        let count = SystemIntentResolution.stoppableTasks(of: sessionId, in: store.tasks).count
        store.stopAllTasks(of: sessionId)
        return count
    }

    /// Answers an approval from the menu bar or a notification (Touch ID first when required).
    func respond(approvalId: String, in sessionId: LocalSessionID, with decision: LocalDecision, feedback: String? = nil) {
        guard let store else { return }
        Task {
            guard await store.waitUntilConnected(launchDaemon: false, timeout: .seconds(5)) else { return }
            // An approval this client has not seen (the app was just launched by the notification)
            // is answered by id; the daemon only needs the id.
            let approval = store.pendingApproval(approvalId, in: sessionId)
                ?? LocalApproval(id: approvalId, callId: "", tool: "", summary: "", subject: "")
            await store.respondAuthenticated(to: approval, in: sessionId, with: decision, feedback: feedback)
        }
    }

    func openPort(_ port: UInt16) {
        if let url = MenuBarModel.url(forPort: port) { NSWorkspace.shared.open(url) }
    }

    private func announce(_ outcome: LocalScheduleOutcome) {
        guard let sessionId = outcome.run.sessionId, notificationContext.enabled else { return }
        let title = outcome.run.status == .succeeded
            ? String(localized: "Scheduled task finished") : String(localized: "Scheduled task failed")
        let body = outcome.run.denied > 0
            ? String(localized: "\(outcome.run.denied) operations were refused by its permissions.")
            : String(localized: "Click to see what it did.")
        notifications.post([SystemNotificationRequest(
            identifier: "schedule.\(sessionId)",
            payload: SystemNotificationPayload(kind: .turnFinished, sessionId: sessionId),
            title: title, subtitle: outcome.name, body: body)])
    }

    private func handle(_ response: SystemNotificationResponse) {
        switch response {
        case .openSession(let sessionId): openSession(sessionId)
        case .openRemoteRequest(let requestId): openRemoteRequest(requestId)
        case let .respond(_, approvalId, decision, _) where approvalId.hasPrefix(ComputerUseActivityCenter.Confirmation.prefix):
            ComputerUseActivityCenter.shared.answer(approvalId: approvalId, allow: decision == .allowOnce)
        case let .respond(sessionId, approvalId, decision, feedback):
            respond(approvalId: approvalId, in: sessionId, with: decision, feedback: feedback)
        case .none: break
        }
    }

    /// Continues a Spotlight result.
    func continueActivity(_ activity: NSUserActivity) {
        if let sessionId = SpotlightIndexer.sessionId(from: activity) { openSession(sessionId) }
    }
}
#endif
