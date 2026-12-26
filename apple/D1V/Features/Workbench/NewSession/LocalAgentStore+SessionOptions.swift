#if canImport(AppKit)
import AppKit
#endif
import Foundation

/// Session options on the store, kept out of `LocalAgentStore.swift`: the model catalogue, the
/// folder's environment, starting a session with options, and changing a running session's
/// model, effort and permission mode.
extension LocalAgentStore {
    func listModels(cwd: String?) async throws -> LocalModelsListResult {
        try await client.listModels(cwd: cwd)
    }

    func envStatus(cwd: String) async throws -> LocalEnvStatus {
        try await client.envStatus(cwd: cwd)
    }

    /// Merges cloud variables into a folder's `.env`. The values are only passed through.
    func mergeEnv(cwd: String, variables: [LocalEnvMergeVariable], mode: LocalEnvMergeMode) async throws -> LocalEnvMergeResult {
        try await client.mergeEnv(LocalEnvMergeParams(cwd: cwd, variables: variables, mode: mode))
    }

    /// Creates a session with `params`, selects it, then sends `text` with its attachments and
    /// mentions in one `sessions.send`. Throws when the session could not be created (nothing has
    /// changed then). When only the message failed, the session is kept and the text is handed
    /// to its composer, so it is not lost.
    @discardableResult
    func startSession(_ params: LocalSessionsCreateParams, text: String, attachments: [LocalAttachment] = [],
                      mentions: [LocalMention] = [], plan: Bool = false) async throws -> LocalSessionInfo {
        let session = try await client.createSession(params)
        directory.upsert(session)
        refreshDerived()
        selectedSessionId = session.id
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty || !attachments.isEmpty {
            do {
                // Before the message: without it the agent would start working.
                if plan { try await setPlanning(true, for: session.id) }
                try await client.send(LocalSessionsSendParams(sessionId: session.id, text: trimmed, attachments: attachments,
                                                              mentions: mentions))
            } catch {
                #if os(macOS)
                NewSessionCenter.shared.composerDrafts[session.id] = trimmed
                #endif
                report(error)
            }
        }
        return session
    }

    /// Starts or ends planning. Returns once the daemon has it, so a message sent next is held to it.
    func setPlanning(_ plan: Bool, for sessionId: LocalSessionID) async throws {
        let session = try await client.setPlanning(plan, for: sessionId)
        directory.patch(sessionId) { $0.plan = session.plan }
        refreshDerived()
    }

    /// The user approved the plan: planning ends and the agent is told to go ahead. A session
    /// that may only read asks from now on, or nothing could be done.
    func carryOutPlan(in sessionId: LocalSessionID) async {
        guard let session = directory[sessionId] else { return }
        let preset = session.presetAfterPlan
        do {
            _ = try await client.setPlanning(false, preset: preset == session.preset ? nil : preset, for: sessionId)
            directory.patch(sessionId) {
                $0.plan = false
                $0.preset = preset
            }
            refreshDerived()
            try await client.send(LocalSessionsSendParams(sessionId: sessionId, text: String(localized: "Carry out the plan.")))
        } catch {
            // Also a lost connection: the user must learn the agent was not told.
            lastError = LocalAgentStore.message(for: error)
        }
    }

    /// Changes a session's permission mode at once; the daemon applies it to the next tool call.
    func setPreset(_ preset: LocalPermissionPreset, for sessionId: LocalSessionID) {
        guard let session = directory[sessionId], session.preset != preset else { return }
        update(sessionId, LocalSessionsUpdateParams(sessionId: sessionId, preset: preset)) { $0.preset = preset }
    }

    /// Changes a session's provider, model and effort at once; the daemon applies them to the
    /// next turn. Already queued messages keep their selection.
    func setModel(_ choice: LocalModelChoice, for sessionId: LocalSessionID) {
        guard let session = directory[sessionId] else { return }
        let providerChanged = session.provider != choice.provider
        let modelChanged = session.model != choice.model
        let effortChanged = choice.effort != nil && session.effort != choice.effort
        guard providerChanged || modelChanged || effortChanged else { return }
        // `provider: ""` switches back to the folder's PAI key.
        let params = LocalSessionsUpdateParams(sessionId: sessionId,
                                               provider: providerChanged ? (choice.provider ?? "") : nil,
                                               model: modelChanged || providerChanged ? choice.model : nil,
                                               effort: effortChanged ? choice.effort : nil)
        update(sessionId, params) {
            $0.provider = choice.provider
            $0.model = choice.model
            if choice.effort != nil { $0.effort = choice.effort }
        }
    }

    /// Archives a session. When the daemon kept the session's worktree because it has changes,
    /// says so and offers to show it.
    func archiveSession(_ sessionId: LocalSessionID) {
        Task {
            do {
                let result = try await client.archiveSession(sessionId)
                #if os(macOS)
                if result.worktreeKept { WorktreeKeptAlert.show(path: result.path, reason: result.reason) }
                #else
                if result.worktreeKept { lastError = WorktreeKeptAlert.message(reason: result.reason) }
                #endif
            } catch {
                report(error)
            }
        }
    }
}

/// Tells the user their session's worktree was kept on archive.
@MainActor
enum WorktreeKeptAlert {
    static func message(reason: String?) -> String {
        if let reason, !reason.isEmpty {
            return String(localized: "The session's worktree was kept because \(reason). Commit or remove it when you are done.")
        }
        return String(localized: "The session's worktree was kept. Commit or remove it when you are done.")
    }

    #if os(macOS)
    static func show(path: String?, reason: String?) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = String(localized: "Worktree Kept")
        alert.informativeText = message(reason: reason)
        if let path { alert.informativeText += "\n\n" + (path as NSString).abbreviatingWithTildeInPath }
        alert.addButton(withTitle: String(localized: "OK"))
        if path != nil { alert.addButton(withTitle: String(localized: "Show in Finder")) }
        if alert.runModal() == .alertSecondButtonReturn, let path {
            LocalSessionActions.revealInFinder(path)
        }
    }
    #endif
}
