#if os(macOS)
import Foundation

/// What the system integrations need from the store, kept out of `LocalAgentStore.swift`.
extension LocalAgentStore {
    /// Sessions (archived included; side questions left out), tasks, pending approvals and
    /// recaps, as plain values.
    var systemSnapshot: SystemSnapshot {
        let sessions = directory.byId.values.filter { $0.sideOf == nil }.sorted {
            $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id < $1.id
        }
        var approvals: [SystemPendingApproval] = []
        var recaps: [LocalSessionID: String] = [:]
        // The states' copied-out approvals and recaps: streaming text does not invalidate them.
        for (sessionId, state) in transcriptStates.sorted(by: { $0.key < $1.key }) {
            approvals += state.pendingApprovals.map { SystemPendingApproval(sessionId: sessionId, approval: $0.approval) }
            if let recap = state.latestWrapUp?.recap { recaps[sessionId] = recap }
        }
        return SystemSnapshot(sessions: sessions, tasks: tasks, approvals: approvals, recaps: recaps, isConnected: connection.isConnected)
    }

    /// The pending approval with this id, if this client has seen it.
    func pendingApproval(_ approvalId: String, in sessionId: LocalSessionID) -> LocalApproval? {
        transcriptStates[sessionId]?.pendingApprovals.first { $0.approval.id == approvalId }?.approval
    }

    /// Connects (starting the daemon when `launchDaemon`) and waits until the connection is up.
    /// Returns false when it is not up within `timeout`.
    func waitUntilConnected(launchDaemon: Bool, timeout: Duration = .seconds(15)) async -> Bool {
        connect(launchDaemon: launchDaemon)
        let deadline = ContinuousClock.now + timeout
        while !connection.isConnected {
            if case .incompatible = connection { return false }
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }

    /// Answers an approval, asking for Touch ID first when the policy says so.
    /// Returns false when authentication failed or was cancelled; nothing is sent then.
    @discardableResult
    func respondAuthenticated(to approval: LocalApproval, in sessionId: LocalSessionID, with decision: LocalDecision,
                              feedback: String? = nil) async -> Bool {
        let required = ApprovalAuthenticationPolicy.requiresAuthentication(
            decision: decision, approval: approval, session: session(sessionId),
            enabled: SystemIntegrationSettings.bool(SystemIntegrationSettings.requireTouchID))
        if required {
            let reason = decision == .allowAlways
                ? String(localized: "always allow “\(approval.subject)”")
                : String(localized: "allow “\(approval.subject)”")
            guard await DeviceOwnerAuthenticator.authenticate(reason: reason) else { return false }
        }
        respond(to: approval, in: sessionId, with: decision, feedback: feedback)
        return true
    }
}
#endif
