#if os(macOS)
import XCTest
@testable import D1V

/// The view model of the background-tasks page.
final class TaskBoardModelTests: XCTestCase {
    private let now: LocalMillis = 1_765_000_000_000

    private func task(_ id: String, _ kind: LocalTaskKind = .shell, session: String = "a", state: LocalTaskState = .running,
                      ports: [UInt16] = [], started: LocalMillis? = nil, ended: LocalMillis? = nil, exit: Int32? = nil,
                      title: String? = nil, command: String? = nil, agent: [String] = ["main"]) -> LocalTaskInfo {
        LocalTaskInfo(id: id, kind: kind, title: title ?? id, origin: LocalOrigin(sessionId: session, agentPath: agent), command: command,
                      state: state, exitCode: exit, ports: ports, createdAt: (started ?? now) - 1000, startedAt: started, endedAt: ended)
    }

    private func session(_ id: String, title: String, updated: LocalMillis, color: UInt8 = 0) -> LocalSessionInfo {
        LocalSessionInfo(id: id, title: title, cwd: "/", state: .idle, model: "m", color: color, lastSeq: 0, createdAt: 0, updatedAt: updated)
    }

    private lazy var tasks: [LocalTaskInfo] = [
        task("dev", .devServer, session: "a", ports: [3000], started: now - 60_000),
        task("test", .shell, session: "a", state: .waiting, started: now - 30_000, agent: ["main", "explore#2"]),
        task("build", .build, session: "a", state: .succeeded, started: now - 90_000, ended: now - 50_000, exit: 0),
        task("docs", .devServer, session: "b", ports: [4321], started: now - 10_000),
        task("lint", .shell, session: "b", state: .failed, started: now - 80_000, ended: now - 70_000, exit: 1, command: "pnpm markdownlint"),
        task("queued", .subagent, session: "c", state: .queued),
    ]
    private lazy var sessions = [session("a", title: "Checkout", updated: now - 100, color: 6), session("b", title: "Docs", updated: now, color: 1)]

    func testBadgeCountsQueuedRunningAndWaiting() {
        XCTAssertEqual(TaskBoardModel.badgeCount(tasks), 4)
        XCTAssertEqual(TaskBoardModel.badgeCount([]), 0)
    }

    func testSortingPutsActiveFirstThenNewestFinished() {
        XCTAssertEqual(TaskBoardModel.sorted(tasks).map(\.id), ["docs", "dev", "test", "queued", "build", "lint"])
    }

    func testGroupingBySession() {
        let groups = TaskBoardModel.groups(tasks: tasks, sessions: sessions, filter: TaskFilter(), grouping: .session)
        // Groups with running work first, most recently updated session first; an unknown session last.
        XCTAssertEqual(groups.map(\.key), [.session("b"), .session("a"), .session("c")])
        XCTAssertEqual(groups[0].title, "Docs")
        XCTAssertEqual(groups[0].color, 1)
        XCTAssertEqual(groups[1].active.map(\.id), ["dev", "test"])
        XCTAssertEqual(groups[1].finished.map(\.id), ["build"])
        XCTAssertEqual(groups[1].sessionId, "a")
        XCTAssertEqual(groups[2].title, "c", "a session that is gone shows its short id")
        XCTAssertNil(groups[2].color)
        XCTAssertEqual(groups.map(\.count).reduce(0, +), tasks.count)
    }

    func testGroupingByKindAndNone() {
        let byKind = TaskBoardModel.groups(tasks: tasks, sessions: sessions, filter: TaskFilter(), grouping: .kind)
        XCTAssertEqual(byKind.map(\.key), [.kind(.shell), .kind(.devServer), .kind(.subagent), .kind(.build)])
        XCTAssertNil(byKind[0].sessionId)
        XCTAssertEqual(byKind[1].active.map(\.id), ["docs", "dev"])
        let flat = TaskBoardModel.groups(tasks: tasks, sessions: sessions, filter: TaskFilter(), grouping: .none)
        XCTAssertEqual(flat.count, 1)
        XCTAssertEqual(flat[0].active.count, 4)
        XCTAssertEqual(flat[0].finished.count, 2)
        XCTAssertTrue(TaskBoardModel.groups(tasks: [], sessions: [], filter: TaskFilter(), grouping: .none).isEmpty)
    }

    func testFilters() {
        func ids(_ filter: TaskFilter) -> Set<String> {
            Set(TaskBoardModel.groups(tasks: tasks, sessions: sessions, filter: filter, grouping: .none).flatMap { $0.active + $0.finished }.map(\.id))
        }
        XCTAssertFalse(TaskFilter().isActive)
        XCTAssertEqual(ids(TaskFilter(sessionId: "b")), ["docs", "lint"])
        XCTAssertEqual(ids(TaskFilter(kind: .devServer)), ["dev", "docs"])
        XCTAssertEqual(ids(TaskFilter(state: .active)), ["dev", "test", "docs", "queued"])
        XCTAssertEqual(ids(TaskFilter(state: .finished)), ["build", "lint"])
        XCTAssertEqual(ids(TaskFilter(state: .state(.failed))), ["lint"])
        XCTAssertEqual(ids(TaskFilter(hasPorts: true)), ["dev", "docs"])
        XCTAssertEqual(ids(TaskFilter(search: "MARKDOWN")), ["lint"])
        XCTAssertEqual(ids(TaskFilter(search: "4321")), ["docs"])
        XCTAssertEqual(ids(TaskFilter(sessionId: "a", hasPorts: true)), ["dev"])
        XCTAssertTrue(TaskFilter(hasPorts: true).isActive)
    }

    func testRecentWindowHidesOldFinishedTasks() {
        let clock = now.localDate
        let hour: LocalMillis = 3_600_000
        var pinned = task("pinned", session: "a", state: .succeeded, started: now - 50 * hour, ended: now - 49 * hour, exit: 0)
        pinned.lifetime = .pinned
        let board = [
            task("dev", .devServer, session: "a", started: now - 72 * hour),
            task("fresh", session: "a", state: .failed, started: now - 2 * hour, ended: now - 1 * hour, exit: 1),
            task("edge", session: "a", state: .succeeded, started: now - 25 * hour, ended: now - 24 * hour, exit: 0),
            task("old", session: "a", state: .succeeded, started: now - 30 * hour, ended: now - 25 * hour, exit: 0),
            pinned,
            task("gone", session: "b", state: .stopped, started: now - 100 * hour, ended: now - 99 * hour),
            task("lostNoEnd", session: "b", state: .lost, started: now - 48 * hour),
        ]

        // Active tasks, anything that ended within 24 hours (inclusive) and pinned tasks stay.
        XCTAssertTrue(TaskBoardModel.isRecent(board[0], now: clock), "a running task is never hidden, however old")
        XCTAssertTrue(TaskBoardModel.isRecent(board[2], now: clock), "exactly 24 hours is still recent")
        XCTAssertFalse(TaskBoardModel.isRecent(board[3], now: clock))
        XCTAssertTrue(TaskBoardModel.isRecent(pinned, now: clock))
        XCTAssertFalse(TaskBoardModel.isRecent(board[6], now: clock), "without an end time it counts from its start")
        XCTAssertTrue(TaskBoardModel.isRecent(board[3], now: clock, keeping: "old"), "the task open in the detail pane stays")

        let page = TaskBoardModel.page(tasks: board, sessions: sessions, filter: TaskFilter(), grouping: .session, now: clock)
        XCTAssertEqual(page.earlierCount, 3)
        XCTAssertEqual(page.groups.map(\.key), [.session("a")], "a session whose tasks are all old disappears")
        XCTAssertEqual(page.groups[0].active.map(\.id), ["dev"])
        XCTAssertEqual(page.groups[0].finished.map(\.id), ["fresh", "edge", "pinned"], "the finished count is what is shown")

        // "Show earlier" lists everything and still reports how many it would hide.
        let all = TaskBoardModel.page(tasks: board, sessions: sessions, filter: TaskFilter(), grouping: .session, now: clock, showsEarlier: true)
        XCTAssertEqual(all.earlierCount, 3)
        XCTAssertEqual(all.groups.map(\.count).reduce(0, +), board.count)
        XCTAssertEqual(all.groups, TaskBoardModel.groups(tasks: board, sessions: sessions, filter: TaskFilter(), grouping: .session))

        // The window applies after the filters, so the "Finished" filter offers the hidden ones too.
        let finished = TaskBoardModel.page(tasks: board, sessions: sessions, filter: TaskFilter(state: .finished), grouping: .none, now: clock)
        XCTAssertEqual(finished.groups.flatMap(\.finished).map(\.id), ["fresh", "edge", "pinned"])
        XCTAssertEqual(finished.earlierCount, 3)
        let failed = TaskBoardModel.page(tasks: board, sessions: sessions, filter: TaskFilter(state: .state(.failed)), grouping: .none, now: clock)
        XCTAssertEqual(failed.earlierCount, 0, "hidden tasks that the filters exclude are not counted")

        // Time passing moves tasks out of the window; nothing hidden when everything is recent.
        let later = TaskBoardModel.page(tasks: board, sessions: sessions, filter: TaskFilter(), grouping: .none, now: clock.addingTimeInterval(2 * 3600))
        XCTAssertEqual(later.groups[0].finished.map(\.id), ["fresh", "pinned"])
        XCTAssertEqual(TaskBoardModel.page(tasks: tasks, sessions: sessions, filter: TaskFilter(), grouping: .none, now: clock).earlierCount, 0)
        XCTAssertTrue(TaskBoardModel.page(tasks: [board[3]], sessions: [], filter: TaskFilter(), grouping: .none, now: clock).groups.isEmpty)
    }

    func testDurationFormatting() {
        XCTAssertEqual(TaskBoardModel.duration(0), "0s")
        XCTAssertEqual(TaskBoardModel.duration(42.9), "42s")
        XCTAssertEqual(TaskBoardModel.duration(185), "3m 05s")
        XCTAssertEqual(TaskBoardModel.duration(3600 + 125), "1h 02m")
        XCTAssertEqual(TaskBoardModel.duration(2 * 86_400 + 3 * 3600 + 59), "2d 3h")
    }

    func testRuntimeAndStatusText() {
        let clock = now.localDate
        XCTAssertEqual(TaskBoardModel.runtime(of: tasks[0], now: clock), 60)
        XCTAssertEqual(TaskBoardModel.runtime(of: tasks[2], now: clock), 40, "a finished task stops counting at its end")
        XCTAssertNil(TaskBoardModel.runtime(of: tasks[5], now: clock))
        XCTAssertEqual(TaskBoardModel.statusText(tasks[0], now: clock), "1m 00s")
        XCTAssertEqual(TaskBoardModel.statusText(tasks[0], now: clock.addingTimeInterval(5)), "1m 05s", "updates as time passes")
        XCTAssertEqual(TaskBoardModel.statusText(tasks[4], now: clock), "exit 1")
        XCTAssertEqual(TaskBoardModel.statusText(tasks[5], now: clock), "Queued")
        XCTAssertEqual(TaskBoardModel.statusText(task("s", state: .stopped, started: now - 5, ended: now), now: clock), "Stopped")
    }

    func testResourceFormatting() {
        XCTAssertEqual(TaskBoardModel.memory(840_000), "840 KB")
        XCTAssertEqual(TaskBoardModel.memory(312_400_000), "312 MB")
        XCTAssertEqual(TaskBoardModel.memory(1_440_000_000), "1.4 GB")
        XCTAssertEqual(TaskBoardModel.cpu(0), "0%")
        XCTAssertEqual(TaskBoardModel.cpu(6.54), "6.5%")
        XCTAssertEqual(TaskBoardModel.cpu(140.2), "140%")
    }

    func testLabels() {
        XCTAssertEqual(TaskBoardModel.agentLabel(["main"]), "main")
        XCTAssertEqual(TaskBoardModel.agentLabel(["main", "explore#2"]), "explore#2")
        XCTAssertEqual(TaskBoardModel.agentLabel([]), "main")
        let byId = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
        XCTAssertEqual(TaskBoardModel.wakeText(.session(sessionId: "a"), sessions: byId), "Wakes Checkout")
        XCTAssertEqual(TaskBoardModel.wakeText(.none, sessions: byId), "Wakes no one")
        XCTAssertEqual(TaskBoardModel.sessionTitle("ses_0123456789", nil), "ses_0123")
        for kind in LocalTaskKind.allCases {
            XCTAssertFalse(TaskBoardModel.kindTitle(kind).isEmpty)
            XCTAssertFalse(TaskBoardModel.kindSymbol(kind).isEmpty)
        }
    }

    func testTimeline() {
        let byId = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
        var lint = tasks[4]
        lint.wake = .session(sessionId: "a")
        lint.pid = 4242
        let note = LocalTranscriptItem(seq: 9, at: now - 75_000, agentPath: ["main"], kind: .taskNote(taskId: "lint", text: "half way"))
        let entries = TaskTimeline.entries(for: lint, sessions: byId, notes: [note])
        XCTAssertEqual(entries.map(\.kind), [.created, .started, .note, .ended, .woke])
        XCTAssertEqual(entries.first?.text, "Started by Docs · main")
        XCTAssertEqual(entries[1].text, "Running as process 4242")
        XCTAssertEqual(entries[3].text, "Failed · exit 1")
        XCTAssertEqual(entries.last?.text, "Woke Checkout")
        XCTAssertEqual(entries.map(\.at), entries.map(\.at).sorted())

        var silent = tasks[0]
        silent.wake = .none
        XCTAssertEqual(TaskTimeline.entries(for: silent, sessions: byId, notes: []).map(\.kind), [.created, .started])
    }

    func testOutputBuffer() {
        var buffer = TaskOutputBuffer()
        XCTAssertNil(buffer.nextOffset)
        buffer.append(LocalTasksTailResult(text: "ready\nGET / 200\n", nextOffset: 16))
        buffer.append(LocalTasksTailResult(text: "GET /cart 500\n", nextOffset: 30))
        XCTAssertEqual(buffer.nextOffset, 30)
        XCTAssertEqual(buffer.lines(matching: ""), ["ready", "GET / 200", "GET /cart 500"])
        XCTAssertEqual(buffer.lines(matching: "get"), ["GET / 200", "GET /cart 500"])
        XCTAssertEqual(buffer.lines(matching: " 500"), ["GET /cart 500"])
        // The log was rewritten from the front: start over.
        buffer.append(LocalTasksTailResult(text: "fresh\n", nextOffset: 6))
        XCTAssertEqual(buffer.lines(matching: ""), ["fresh"])

        var big = TaskOutputBuffer()
        big.append(LocalTasksTailResult(text: String(repeating: "x\n", count: TaskOutputBuffer.limit), nextOffset: 1))
        XCTAssertLessThanOrEqual(big.text.count, TaskOutputBuffer.limit)
        XCTAssertTrue(big.text.hasPrefix("x"), "trimming keeps whole lines")
    }
}
#endif
