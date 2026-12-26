import Foundation

/// The composer's calls on the store: messages with attachments and mentions, file search,
/// custom commands, forks, side questions, subtasks and compaction.
extension LocalAgentStore {
    /// Sends a message with its attachments and mentions. Throws, so the composer can give the
    /// draft back when the daemon refused it.
    func sendMessage(_ text: String, attachments: [LocalAttachment] = [], mentions: [LocalMention] = [],
                     to sessionId: LocalSessionID, delivery: LocalDelivery = .queue) async throws {
        var message = LocalSessionsSendParams(sessionId: sessionId, text: text, delivery: delivery,
                                              attachments: attachments, mentions: mentions)
        message.target = session(sessionId).map { LocalModelDefault(provider: $0.provider, model: $0.model) }
        try await client.send(message)
    }

    func searchFiles(cwd: String, query: String, limit: UInt32 = 50) async throws -> LocalFilesSearchResult {
        try await client.searchFiles(LocalFilesSearchParams(cwd: cwd, query: query, limit: limit))
    }

    func listCommands(cwd: String) async throws -> [LocalCustomCommand] {
        try await client.listCommands(cwd: cwd)
    }

    func expandCommand(cwd: String, name: String, arguments: String) async throws -> String {
        try await client.expandCommand(LocalCommandsExpandParams(cwd: cwd, name: name, arguments: arguments))
    }

    /// Forks a session and selects the fork.
    @discardableResult
    func forkSession(_ sessionId: LocalSessionID, throughSeq: UInt64? = nil, select: Bool = true) async throws -> LocalSessionInfo {
        let fork = try await client.forkSession(LocalSessionsForkParams(sessionId: sessionId, throughSeq: throughSeq))
        directory.upsert(fork)
        refreshDerived()
        if select { selectedSessionId = fork.id }
        return fork
    }

    /// Asks a side question; the side session is subscribed to, not selected.
    func askSide(_ text: String, in sessionId: LocalSessionID) async throws -> LocalSessionInfo {
        let side = try await client.sideSession(LocalSessionsSideParams(sessionId: sessionId, text: text))
        directory.upsert(side)
        refreshDerived()
        open(side.id)
        return side
    }

    /// Starts a linked subtask of `parent` in the same folder, with the same options, and sends
    /// it `prompt`. The current selection does not change.
    func startSubtask(of parent: LocalSessionInfo, prompt: String) async throws -> LocalSessionInfo {
        let params = LocalSessionsCreateParams(cwd: parent.cwd, preset: parent.preset, engine: parent.engine, provider: parent.provider,
                                               model: parent.model.isEmpty ? nil : parent.model, effort: parent.effort,
                                               reportTo: parent.id)
        let session = try await client.createSession(params)
        directory.upsert(session)
        refreshDerived()
        try await client.send(LocalSessionsSendParams(sessionId: session.id, text: prompt))
        return session
    }

    /// Takes the session back to just after event `throughSeq`: its conversation, the files it
    /// changed, or both. The returned event is applied at once (it also arrives as a notification;
    /// the copy that comes second is dropped by its seq), so the rows go before the call returns.
    /// Returns what happened to files, nil when they were not touched.
    @discardableResult
    func rewindSession(_ sessionId: LocalSessionID, throughSeq: UInt64, scope: LocalRewindScope = .conversation) async throws -> LocalFileRestoreReport? {
        // Left out for the conversation alone: the shape every daemon knows.
        let params = LocalSessionsRewindParams(sessionId: sessionId, throughSeq: throughSeq, restore: scope == .conversation ? nil : scope)
        let result = try await client.rewindSession(params)
        if result.event.sessionId == sessionId { apply(.event(result.event)) }
        return result.files
    }

    /// What rewinding to just after `throughSeq` would do to files. Changes nothing.
    func previewRewind(_ sessionId: LocalSessionID, throughSeq: UInt64) async throws -> LocalSessionsRewindPreview {
        try await client.previewRewind(LocalSessionsRewindPreviewParams(sessionId: sessionId, throughSeq: throughSeq))
    }

    func compactSession(_ sessionId: LocalSessionID) async throws {
        try await client.compactSession(sessionId)
    }

    /// The user's messages of a session, oldest first (the composer's prompt history).
    func userMessages(of sessionId: LocalSessionID) -> [String] {
        transcriptItems(for: sessionId).compactMap { item in
            if case let .message(.user, text) = item.kind { return text }
            return nil
        }
    }

    /// The text of the latest assistant reply of the main agent.
    func lastAssistantText(of sessionId: LocalSessionID) -> String? {
        for item in transcriptItems(for: sessionId).reversed() where !item.isFromSubagent {
            if case let .assistant(_, text) = item.kind, !text.isEmpty { return LocalProposedPlan.plain(text) }
        }
        return nil
    }
}
