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
        XCTAssertEqual(transcript.lastSeq, 18)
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
        await eventually { store.transcript(for: "ses_checkout").lastSeq == 18 }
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
        await eventually { store.transcript(for: "ses_checkout").lastSeq == 18 }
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
        let daemon = DemoLocalDaemon(stepDelay: 0.01, tickInterval: nil, titleDelay: 0.3)
        let store = LocalAgentStore.scripted { daemon.connect() }
        store.connect(launchDaemon: false)
        await eventually { store.connection.isConnected && store.sessions.count == 5 }
        await store.createSession(in: URL(fileURLWithPath: "/Users/avery/code/new-app"))
        let id = store.selectedSessionId
        await eventually("no heuristic title") { store.selectedSession?.title == "Work in new-app" }
        XCTAssertEqual(store.selectedSession?.titleSource, .auto)
        await eventually("no generated title") { store.selectedSession?.title == "Get new-app running" }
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
#endif
