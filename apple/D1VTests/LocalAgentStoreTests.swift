#if os(macOS)
import XCTest
@testable import D1V

/// The store over the scripted demo daemon: the same path the app takes in demo mode.
@MainActor
final class LocalAgentStoreTests: XCTestCase {
    private func makeStore() -> (LocalAgentStore, DemoLocalDaemon) {
        let daemon = DemoLocalDaemon(stepDelay: 0.01, tickInterval: nil)
        let store = LocalAgentStore.scripted { daemon.connect() }
        store.connect(launchDaemon: false)
        return (store, daemon)
    }

    func testHoverPageOpensSynchronouslyWithoutSpeculativeSubscription() async {
        let (store, _) = makeStore()
        await eventually { store.isLoaded("ses_checkout") }
        let id = "ses_docs"
        await store.preload(id)
        XCTAssertNil(store.transcriptStates[id])
        let start = ContinuousClock.now
        store.selectedSessionId = id
        let elapsed = start.duration(to: .now)
        XCTAssertTrue(store.isLoaded(id), "the first frame needs no async round trip")
        XCTAssertEqual(store.transcript(for: id).lastSeq, store.session(id)?.lastSeq)
        print("PERF warm history selection (store only) \(elapsed)")
    }

    func testWarmPageMustStillMatchTheSession() async throws {
        let (store, _) = makeStore()
        await eventually { store.isLoaded("ses_checkout") }
        let id = "ses_docs"
        await store.preload(id)
        var changed = try XCTUnwrap(store.session(id))
        changed.lastSeq += 1
        changed.updatedAt += 1
        store.apply(.sessionChanged(changed))
        store.selectedSessionId = id
        XCTAssertFalse(store.isLoaded(id))
        await eventually { store.isLoaded(id) }
    }

    func testRapidSwitchesKeepEachHistoryAndLastSelection() async {
        let (store, _) = makeStore()
        await eventually { store.sessions.count == 5 }
        let ids = store.sessions.map(\.id)
        for _ in 0..<40 {
            for id in ids { store.selectedSessionId = id }
        }
        await eventually { ids.allSatisfy { store.isLoaded($0) } }
        XCTAssertEqual(store.selectedSessionId, ids.last)
        XCTAssertEqual(store.transcript(for: "ses_checkout").lastSeq, 19)
        for id in ids {
            let cached = store.transcriptStates[id]
            store.selectedSessionId = id
            XCTAssertTrue(store.isLoaded(id))
            XCTAssertTrue(cached === store.transcriptStates[id])
            XCTAssertEqual(store.transcript(for: id).sessionId, id)
        }
    }

    func testFailedFirstReadIsRetriedOnConnection() async {
        let daemon = DemoLocalDaemon(stepDelay: 0.01, tickInterval: nil)
        let store = LocalAgentStore.scripted { daemon.connect() }
        let id = "ses_checkout"
        store.selectedSessionId = id
        await eventually { store.transcriptStates[id]?.loadError != nil }
        XCTAssertFalse(store.isLoaded(id))
        store.connect(launchDaemon: false)
        await eventually { store.isLoaded(id) }
        XCTAssertNil(store.transcriptStates[id]?.loadError)
        XCTAssertEqual(store.transcript(for: id).lastSeq, 19)
    }

    func testLoadsTheDemoScenario() async {
        let (store, _) = makeStore()
        await eventually("scenario not loaded") { store.sessions.count == 5 && store.tasks.count == 6 }
        XCTAssertEqual(store.sessions.map(\.id), ["ses_checkout", "ses_docs", "ses_explore", "ses_release", "ses_emails"],
                       "most recently updated first")
        XCTAssertEqual(store.session("ses_explore")?.parentId, "ses_checkout")
        XCTAssertEqual(Set(store.sessions.map(\.folder)).count, 3, "three project folders")
        XCTAssertTrue(store.sessions.allSatisfy { $0.emoji != nil && $0.branch != nil })
        XCTAssertEqual(store.activeTaskCount, 4)
        XCTAssertEqual(store.selectedSessionId, "ses_checkout", "the first session opens by itself")
        await eventually("history not replayed") { store.transcript(for: "ses_checkout").pendingApprovals.count == 1 }
        let transcript = store.transcript(for: "ses_checkout")
        XCTAssertEqual(transcript.lastSeq, 19)
        XCTAssertEqual(transcript.todo?.items.count, 4)
        XCTAssertTrue(transcript.items.contains { $0.isFromSubagent })
        XCTAssertEqual(transcript.pendingApprovals.first?.approval.grantPattern, "src/lib/**")

        let groups = TaskBoardModel.groups(tasks: store.tasks, sessions: store.sessions, filter: TaskFilter(), grouping: .session)
        XCTAssertEqual(groups.map(\.sessionId), ["ses_checkout", "ses_docs"])
        XCTAssertEqual(groups.first?.finished.map(\.id), ["task_build"])
        XCTAssertEqual(store.board["task_vitest"]?.origin.agentPath, ["main", "explore#2"])
    }

    func testApprovalPlaysThroughToARecap() async {
        let (store, _) = makeStore()
        await eventually { store.transcript(for: "ses_checkout").pendingApprovals.count == 1 }
        let approval = store.transcript(for: "ses_checkout").pendingApprovals[0].approval
        store.respond(to: approval, in: "ses_checkout", with: .allowOnce)
        await eventually("no recap") { store.transcript(for: "ses_checkout").latestWrapUp != nil }
        let transcript = store.transcript(for: "ses_checkout")
        XCTAssertTrue(transcript.pendingApprovals.isEmpty)
        XCTAssertEqual(transcript.latestWrapUp?.actions, ["Add the file", "Not now"])
        XCTAssertEqual(transcript.changes.first?.path, "src/lib/components/PayButtons.svelte")
        XCTAssertTrue(transcript.live.isEmpty, "streamed text was replaced by the final event")
        XCTAssertEqual(transcript.todo?.completedCount, 4)
        await eventually { store.board["task_explore"]?.state == .succeeded }
        await eventually { store.session("ses_checkout")?.state == .idle }
    }

    func testRejectingWithANoteLetsTheAgentContinueWithIt() async {
        let (store, _) = makeStore()
        await eventually { store.transcript(for: "ses_checkout").pendingApprovals.count == 1 }
        let approval = store.transcript(for: "ses_checkout").pendingApprovals[0].approval
        store.respond(to: approval, in: "ses_checkout", with: .reject, feedback: "  Put it under the order summary instead ")
        await eventually("no recap") { store.transcript(for: "ses_checkout").latestWrapUp != nil }
        let replies = store.transcript(for: "ses_checkout").items.compactMap { item -> String? in
            if case let .assistant(_, text) = item.kind { return text }
            return nil
        }
        XCTAssertTrue(replies.last?.contains("“Put it under the order summary instead”") == true, "the daemon got the trimmed note")
    }

    func testDemoHasABackgroundResult() async {
        let (store, _) = makeStore()
        await eventually { store.transcript(for: "ses_checkout").lastSeq == 19 }
        let results = store.transcript(for: "ses_checkout").items.compactMap { item -> LocalBackgroundResult? in
            if case let .message(_, text) = item.kind { return LocalBackgroundResult.parse(text) }
            return nil
        }
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first?.name, "explore#1")
        XCTAssertEqual(results.first?.status, "completed")
        XCTAssertTrue(results.first?.body.hasPrefix("The shop pins") == true)
    }

    func testTaskActionsAndTail() async {
        let (store, _) = makeStore()
        await eventually { store.tasks.count == 6 }
        store.stopTask("task_dev_shop")
        await eventually { store.board["task_dev_shop"]?.state == .stopped }
        XCTAssertEqual(store.activeTaskCount, 3)
        store.restartTask("task_dev_shop")
        await eventually { store.board["task_dev_shop"]?.state == .running }
        store.setPinned(true, taskId: "task_dev_shop")
        await eventually { store.board["task_dev_shop"]?.lifetime == .pinned }
        store.stopAllTasks(of: "ses_docs")
        await eventually { store.board["task_dev_docs"]?.state == .stopped }

        var output = TaskOutputBuffer()
        if let first = await store.tail("task_build", offset: nil) { output.append(first) }
        XCTAssertTrue(output.text.contains("built in"))
        if let next = await store.tail("task_build", offset: output.nextOffset) { output.append(next) }
        XCTAssertEqual(output.lines(matching: "built").count, 1, "reading from next_offset adds nothing twice")
    }

    func testReconnectDoesNotDuplicateTheTranscript() async {
        let (store, daemon) = makeStore()
        await eventually { store.transcript(for: "ses_checkout").lastSeq == 19 }
        let before = store.transcript(for: "ses_checkout")
        let opened = daemon.openedConnectionCount
        daemon.dropConnections()
        // The store applies notifications once per frame, so a quick reconnect may never show
        // as disconnected there: wait for the new connection itself.
        await eventually("did not reconnect") { daemon.openedConnectionCount > opened && store.connection.isConnected }
        store.send("Keep going", to: "ses_checkout")
        await eventually("reply not received") { store.transcript(for: "ses_checkout").lastSeq > 18 && store.transcript(for: "ses_checkout").runningTurnId == nil }
        let after = store.transcript(for: "ses_checkout")
        XCTAssertEqual(Array(after.items.prefix(before.items.count)), before.items)
        let messages = after.items.filter { if case .message(_, "Keep going") = $0.kind { return true }; return false }
        XCTAssertEqual(messages.count, 1)
    }

    func testCreatingASessionSelectsIt() async {
        let (store, _) = makeStore()
        await eventually { store.connection.isConnected && store.sessions.count == 5 }
        await store.createSession(in: URL(fileURLWithPath: "/Users/avery/code/new-app"))
        XCTAssertEqual(store.selectedSession?.title, DemoLocalDaemon.placeholderTitle, "the daemon names the session")
        XCTAssertEqual(store.selectedSession?.titleSource, .placeholder)
        XCTAssertEqual(store.selectedSession?.folder, "/Users/avery/code/new-app")
        XCTAssertEqual(store.sessions.count, 6)
    }

    func testNewSessionTitleGoesFromPlaceholderToGenerated() async {
        // The heuristic title only shows until the generated one arrives: with a short delay a
        // busy machine could step over it between two polls, so it stays for a full second.
        let daemon = DemoLocalDaemon(stepDelay: 0.01, tickInterval: nil, titleDelay: 1.5)
        let store = LocalAgentStore.scripted { daemon.connect() }
        store.connect(launchDaemon: false)
        await eventually { store.connection.isConnected && store.sessions.count == 5 }
        await store.createSession(in: URL(fileURLWithPath: "/Users/avery/code/new-app"))
        let id = store.selectedSessionId
        await eventually("no heuristic title") { store.selectedSession?.title == "Work in new-app" }
        XCTAssertEqual(store.selectedSession?.titleSource, .auto)
        await eventually(timeout: 6, "no generated title") { store.selectedSession?.title == "Get new-app running" }
        XCTAssertEqual(store.selectedSession?.emoji, "🚀")
        XCTAssertEqual(store.selectedSessionId, id)
    }

    func testRenameMakesTheTitleTheUsersAndStopsRegeneration() async {
        let daemon = DemoLocalDaemon(stepDelay: 0.01, tickInterval: nil, titleDelay: 0.3)
        let store = LocalAgentStore.scripted { daemon.connect() }
        store.connect(launchDaemon: false)
        await eventually { store.connection.isConnected && store.sessions.count == 5 }
        await store.createSession(in: URL(fileURLWithPath: "/Users/avery/code/new-app"))
        guard let id = store.selectedSessionId else { return XCTFail("no session") }
        store.rename(id, to: "  My own title  ")
        XCTAssertEqual(store.session(id)?.title, "My own title", "shown at once")
        XCTAssertEqual(store.session(id)?.titleSource, .user)
        store.setEmoji("🐛", for: id)
        XCTAssertEqual(store.session(id)?.emoji, "🐛")
        // Past the generated title's time: the daemon kept the user's title.
        try? await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(store.session(id)?.title, "My own title")
        XCTAssertEqual(store.session(id)?.titleSource, .user)
        XCTAssertEqual(store.session(id)?.emoji, "🐛")
        store.rename(id, to: "   ")
        XCTAssertEqual(store.session(id)?.title, "My own title", "an empty title is ignored")
    }

    func testFirstMessageRetitlesASessionTheUserHasNotNamed() async {
        let daemon = DemoLocalDaemon(stepDelay: 0.01, tickInterval: nil, titleDelay: 0.2)
        let store = LocalAgentStore.scripted { daemon.connect() }
        store.connect(launchDaemon: false)
        await eventually { store.connection.isConnected && store.sessions.count == 5 }
        store.send("fix the crash on launch please", to: "ses_emails")
        await eventually("no generated title") { store.session("ses_emails")?.title == "Fix the crash on launch" }
        XCTAssertEqual(store.session("ses_emails")?.emoji, "🐛")
        // A session the user named keeps its title.
        store.send("Another first message", to: "ses_docs")
        try? await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(store.session("ses_docs")?.title, "Fix docs links")
    }

    func testDefaultFolderAndTaskCountsPerSession() async {
        let (store, _) = makeStore()
        await eventually { store.sessions.count == 5 && store.tasks.count == 6 }
        XCTAssertEqual(store.activeTaskCountBySession["ses_checkout"], 3)
        XCTAssertEqual(store.activeTaskCountBySession["ses_docs"], 1)
        XCTAssertNil(store.activeTaskCountBySession["ses_release"])
        store.selectedSessionId = "ses_release"
        XCTAssertEqual(store.defaultFolder?.path, "/Users/avery/code/bloom-cli")
    }

    /// A stale `session.changed` (the echo of an earlier `sessions.update`) arriving after a
    /// newer local change must not put the earlier values back on screen.
    func testStaleSessionEchoDoesNotUndoANewerLocalChange() async throws {
        let daemon = DemoLocalDaemon(stepDelay: 0.01, tickInterval: nil)
        let gate = UpdateGate(daemon: daemon)
        let store = LocalAgentStore.scripted { gate.connect() }
        store.connect(launchDaemon: false)
        await eventually { store.connection.isConnected && store.session("ses_docs") != nil }
        let original = try XCTUnwrap(store.session("ses_docs"))
        var shown: [LocalSessionInfo] = []
        func look() { if let session = store.session("ses_docs") { shown.append(session) } }

        // Two changes in a row; neither request has an answer yet.
        store.setModel(LocalModelChoice(provider: "openrouter", model: "qwen/qwen3-coder"), for: "ses_docs")
        store.setModel(LocalModelChoice(provider: "openrouter", model: "openai/gpt-5.1", effort: .medium), for: "ses_docs")
        await eventually("updates not sent") { gate.held.count == 2 }
        look()

        // The first update's echo arrives after the second change.
        var echo1 = original
        echo1.provider = "openrouter"
        echo1.model = "qwen/qwen3-coder"
        echo1.updatedAt += 1
        store.apply(.sessionChanged(echo1))
        look()
        gate.answer(0)
        await eventually("first reply not handled") { gate.answered == 1 }
        try? await Task.sleep(for: .milliseconds(50))
        look()

        var echo2 = echo1
        echo2.model = "openai/gpt-5.1"
        echo2.effort = .medium
        echo2.updatedAt += 1
        store.apply(.sessionChanged(echo2))
        gate.answer(1)
        try? await Task.sleep(for: .milliseconds(50))
        look()
        XCTAssertFalse(shown.isEmpty)
        for session in shown {
            XCTAssertEqual(session.provider, "openrouter")
            XCTAssertEqual(session.model, "openai/gpt-5.1", "the stale echo put the earlier model back")
            XCTAssertEqual(session.effort, .medium)
        }

        // Settled: the daemon decides again.
        var later = echo2
        later.model = "deepseek-v3.2"
        later.provider = nil
        later.updatedAt += 1
        store.apply(.sessionChanged(later))
        XCTAssertEqual(store.session("ses_docs")?.model, "deepseek-v3.2")

        // A failed update goes back to the daemon's value; other fields the daemon changed meanwhile stay.
        store.setPreset(.readOnly, for: "ses_docs")
        XCTAssertEqual(store.session("ses_docs")?.preset, .readOnly, "shown at once")
        await eventually("update not sent") { gate.held.count == 3 }
        var renamed = later
        renamed.title = "Docs links, renamed elsewhere"
        renamed.updatedAt += 1
        store.apply(.sessionChanged(renamed))
        XCTAssertEqual(store.session("ses_docs")?.preset, .readOnly, "still pending")
        XCTAssertEqual(store.session("ses_docs")?.title, "Docs links, renamed elsewhere")
        gate.answer(2, failing: "preset rejected")
        await eventually("not rolled back") { store.session("ses_docs")?.preset == original.preset }
        XCTAssertEqual(store.session("ses_docs")?.title, "Docs links, renamed elsewhere")
        XCTAssertEqual(store.lastError, "preset rejected")
    }

    // MARK: Pending messages

    private func messages(_ text: String, in store: LocalAgentStore, _ sessionId: LocalSessionID) -> Int {
        store.transcriptItems(for: sessionId).filter { if case .message(_, text) = $0.kind { return true }; return false }.count
    }

    func testAQueuedMessageShowsAsPendingThenRunsAfterTheTurnWithoutShowingTwice() async {
        // Slow steps, so the turn is still running while the message is queued.
        let daemon = DemoLocalDaemon(stepDelay: 0.08, tickInterval: nil)
        let store = LocalAgentStore.scripted { daemon.connect() }
        store.connect(launchDaemon: false)
        await eventually { store.connection.isConnected && store.sessions.count == 5 }
        let id = DemoLocalDaemon.emailsSession
        store.open(id)
        store.send("Look at the crash", to: id)
        await eventually("no turn") { store.session(id)?.state == .running }
        store.send("Then add a test", to: id, delivery: .queue)
        await eventually("not shown as pending") { store.pendingMessages(for: id).map(\.text) == ["Then add a test"] }
        XCTAssertEqual(store.pendingMessages(for: id).first?.delivery, .queue)
        XCTAssertEqual(messages("Then add a test", in: store, id), 0, "not sent yet")
        // Until the next turn takes it, it is pending or sent, never both.
        var both = false
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline, messages("Then add a test", in: store, id) == 0 {
            try? await Task.sleep(for: .milliseconds(2))
            if !store.pendingMessages(for: id).isEmpty, messages("Then add a test", in: store, id) > 0 { both = true }
        }
        if !store.pendingMessages(for: id).isEmpty, messages("Then add a test", in: store, id) > 0 { both = true }
        XCTAssertFalse(both, "the pending row and the sent message showed together")
        XCTAssertEqual(messages("Then add a test", in: store, id), 1)
        XCTAssertTrue(store.pendingMessages(for: id).isEmpty)
        XCTAssertNil(store.lastError)
    }

    func testCancelGivesTheMessageBackAndItNeverRuns() async throws {
        let (store, _) = makeStore()
        await eventually { store.connection.isConnected && store.sessions.count == 5 }
        // The release session's turn keeps running in the demo.
        let id = DemoLocalDaemon.releaseSession
        store.open(id)
        store.send("Draft the notes in French", to: id, delivery: .queue)
        await eventually { store.pendingMessages(for: id).count == 1 }
        let pending = try XCTUnwrap(store.pendingMessages(for: id).first)
        guard case .done(let cancelled) = try await store.cancelPending(pending.id, in: id) else { return XCTFail("not cancelled") }
        XCTAssertEqual(cancelled.text, "Draft the notes in French")
        XCTAssertTrue(store.pendingMessages(for: id).isEmpty, "gone at once")
        let again = try await store.cancelPending(pending.id, in: id)
        XCTAssertEqual(again, .alreadySent, "a second cancel is too late")

        // Back into the composer: into an empty field as is, before a started draft otherwise.
        let composer = ComposerCenter.shared.state(for: id, store: store)
        composer.restoreCancelled(cancelled)
        XCTAssertEqual(composer.exported.text, "Draft the notes in French")
        composer.setPlainText("and keep it short")
        composer.restoreCancelled(cancelled)
        XCTAssertEqual(composer.exported.text, "Draft the notes in French\n\nand keep it short")
        composer.clear()
        XCTAssertEqual(messages("Draft the notes in French", in: store, id), 0)
    }

    func testSendNowTurnsAQueuedMessageIntoOneTheTurnReads() async throws {
        let (store, daemon) = makeStore()
        await eventually { store.connection.isConnected && store.sessions.count == 5 }
        let id = DemoLocalDaemon.releaseSession
        store.open(id)
        store.send("Bump the version too", to: id, delivery: .queue)
        await eventually { store.pendingMessages(for: id).count == 1 }
        let pending = try XCTUnwrap(store.pendingMessages(for: id).first)
        XCTAssertTrue(store.isWorking(id), "Send now is offered")
        guard case .done(let promoted) = try await store.promotePending(pending.id, in: id) else { return XCTFail("not promoted") }
        XCTAssertEqual(promoted.delivery, .steer)
        XCTAssertEqual(daemon.receivedParams(LocalMethod.inboxPromote, as: LocalInboxItemRef.self).map(\.id), [pending.id])
        await eventually("not read by the turn") { self.messages("Bump the version too", in: store, id) == 1 }
        await eventually { store.pendingMessages(for: id).isEmpty }
        let late = try await store.promotePending(pending.id, in: id)
        XCTAssertEqual(late, .alreadySent)
    }

    func testAnOlderDaemonShowsNoPendingRowsAndNoError() async {
        let daemon = DemoLocalDaemon(stepDelay: 0.01, tickInterval: nil, supportsInbox: false)
        let store = LocalAgentStore.scripted { daemon.connect() }
        store.connect(launchDaemon: false)
        await eventually { store.connection.isConnected && store.sessions.count == 5 }
        let id = DemoLocalDaemon.releaseSession
        store.open(id)
        await eventually("inbox.list not tried") { !daemon.receivedParams(LocalMethod.inboxList, as: LocalSessionRef.self).isEmpty }
        await eventually { !store.inboxSupported }
        store.send("Anything", to: id, delivery: .queue)
        await eventually { self.messages("Anything", in: store, id) == 1 }
        XCTAssertTrue(store.pendingMessages.isEmpty)
        XCTAssertNil(store.lastError)
    }

    private func session(_ id: String, state: String) throws -> LocalSessionInfo {
        try JSONDecoder().decode(LocalSessionInfo.self, from: Data("""
        {"id":"\(id)","title":"T","cwd":"/x","state":"\(state)","preset":"ask","engine":"native","model":"m","color":4,
         "last_seq":0,"created_at":1,"updated_at":2}
        """.utf8))
    }

    func testPendingRowsDoNotFlashForAnIdleSessionAndLeaveWithTheirMessage() async throws {
        let store = LocalAgentStore.scripted { ScriptedLocalTransport() }
        store.apply(.sessionChanged(try session("idle", state: "idle")))
        store.apply(.sessionChanged(try session("busy", state: "running")))
        let item = LocalInboxEntry(id: "inb_1", text: "next", createdAt: 100)

        // An idle session takes a message at once: it does not show as pending first…
        store.apply(.inboxChanged(LocalInboxChanged(sessionId: "idle", items: [item])))
        XCTAssertTrue(store.pendingMessages(for: "idle").isEmpty)
        store.apply(.event(LocalEvent(sessionId: "idle", seq: 1, at: 120, body: .message(source: .user, text: "next"))))
        store.apply(.inboxChanged(LocalInboxChanged(sessionId: "idle", items: [])))
        try await Task.sleep(for: LocalAgentStore.pendingRevealDelay + .milliseconds(150))
        XCTAssertTrue(store.pendingMessages(for: "idle").isEmpty)
        // …but one it does not take shows after a moment.
        store.apply(.inboxChanged(LocalInboxChanged(sessionId: "idle", items: [item])))
        await eventually("held message not shown") { store.pendingMessages(for: "idle") == [item] }

        // While working, at once; the message event removes it before `inbox.changed` does.
        let system = LocalInboxEntry(id: "inb_s", text: "<note>", source: .system, createdAt: 100)
        store.apply(.inboxChanged(LocalInboxChanged(sessionId: "busy", items: [item, system])))
        XCTAssertEqual(store.pendingMessages(for: "busy"), [item], "only the user's messages")
        // A replayed older message with the same text is not this one.
        store.apply(.event(LocalEvent(sessionId: "busy", seq: 1, at: 50, body: .message(source: .user, text: "next"))))
        XCTAssertEqual(store.pendingMessages(for: "busy"), [item])
        store.apply(.event(LocalEvent(sessionId: "busy", seq: 2, at: 150, body: .message(source: .user, text: "next"))))
        XCTAssertTrue(store.pendingMessages(for: "busy").isEmpty)
        XCTAssertEqual(store.transcriptItems(for: "busy").count, 2)
    }

    func testAppliesNotificationsDirectly() {
        let store = LocalAgentStore.scripted { ScriptedLocalTransport() }
        let task = LocalTaskInfo(id: "k", kind: .shell, title: "t", origin: LocalOrigin(sessionId: "s"), state: .running, createdAt: 0)
        store.apply(.taskChanged(task))
        store.apply(.event(LocalEvent(sessionId: "s", seq: 1, at: 0, body: .message(source: .user, text: "hi"))))
        store.apply(.event(LocalEvent(sessionId: "s", seq: 1, at: 0, body: .message(source: .user, text: "hi"))))
        store.apply(.streamDelta(LocalStreamDelta(sessionId: "s", turnId: "t1", text: "x")))
        store.apply(.unknown(method: "later"))
        XCTAssertEqual(store.activeTaskCount, 1)
        XCTAssertEqual(store.transcript(for: "s").items.count, 1)
        XCTAssertEqual(store.transcript(for: "s").live.first?.text, "x")
    }
}
/// Passes every request to the demo daemon except `sessions.update`, which it holds until the
/// test answers it. Held updates never reach the daemon, so it sends no `session.changed` for
/// them either: the test delivers those itself, in the order it wants.
private final class UpdateGate: @unchecked Sendable {
    private let daemon: DemoLocalDaemon
    private let lock = NSLock()
    private var requests: [UInt64] = []
    private var answers = 0
    private var transport: GateTransport?

    init(daemon: DemoLocalDaemon) { self.daemon = daemon }

    var held: [UInt64] { lock.lock(); defer { lock.unlock() }; return requests }
    var answered: Int { lock.lock(); defer { lock.unlock() }; return answers }

    func connect() -> LocalTransport {
        let transport = GateTransport(inner: daemon.connect(), gate: self)
        lock.lock(); self.transport = transport; lock.unlock()
        return transport
    }

    fileprivate func hold(_ id: UInt64) { lock.lock(); requests.append(id); lock.unlock() }

    func answer(_ index: Int, failing message: String? = nil) {
        lock.lock()
        let id = requests[index]
        let transport = self.transport
        answers += 1
        lock.unlock()
        let line = message.map { try? LocalFrameEncoder.errorResponse(id: id, error: LocalRPCError(code: .internal, message: $0)) }
            ?? (try? LocalFrameEncoder.response(id: id, result: LocalEmpty()))
        if let line { transport?.inject(line) }
    }
}

private final class GateTransport: LocalTransport, @unchecked Sendable {
    private let inner: ScriptedLocalTransport
    private weak var gate: UpdateGate?
    private let stream: AsyncThrowingStream<String, Error>
    private let continuation: AsyncThrowingStream<String, Error>.Continuation

    init(inner: ScriptedLocalTransport, gate: UpdateGate) {
        self.inner = inner
        self.gate = gate
        (stream, continuation) = AsyncThrowingStream.makeStream(of: String.self, throwing: Error.self)
        let continuation = self.continuation
        Task {
            do {
                for try await line in inner.lines() { continuation.yield(line) }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
    }

    func inject(_ line: String) { continuation.yield(line) }

    func send(_ line: String) async throws {
        if case let .request(id, method)? = try? LocalFrame.classify(Data(line.utf8)), method == LocalMethod.sessionsUpdate {
            gate?.hold(id)
            return
        }
        try await inner.send(line)
    }

    func lines() -> AsyncThrowingStream<String, Error> { stream }

    func close() { inner.close() }
}
#endif
