#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import D1V

/// Measurements of the local workbench's hot paths: reducers, streaming, derived view models,
/// decoding, Markdown and one hosted transcript. Every test prints `PERF <name> <value> <unit>`
/// lines; none of them has a baseline or a threshold, so they never fail on a slow machine.
/// Sizes can be lowered for a quick run with `TEST_RUNNER_PERF_EVENTS=<n>`.
@MainActor
final class LocalPerformanceTests: XCTestCase {
    private static let eventCount = Int(ProcessInfo.processInfo.environment["PERF_EVENTS"] ?? "") ?? 50_000
    private static let storeRuns = Int(ProcessInfo.processInfo.environment["PERF_STORE_RUNS"] ?? "") ?? 3
    private static let events = PerfFixtures.events(count: eventCount)

    private func makeStore() -> LocalAgentStore {
        LocalAgentStore.scripted { ScriptedLocalTransport() }
    }

    private func populated(sessions: Int, tasks: Int) -> LocalAgentStore {
        let store = makeStore()
        for session in PerfFixtures.sessions(count: sessions) { store.apply(.sessionChanged(session)) }
        for task in PerfFixtures.tasks(count: tasks, sessions: sessions) { store.apply(.taskChanged(task)) }
        return store
    }

    private func sidebarRead(_ store: LocalAgentStore) {
        _ = store.sessions
        _ = store.activeTaskCountBySession
        _ = store.activeTaskCount
        _ = store.connection
    }

    private func sidebarRecompute(_ store: LocalAgentStore) {
        _ = SessionSidebarModel.groups(sessions: store.sessions, query: "")
        _ = store.activeTaskCountBySession
        _ = store.activeTaskCount
    }

    // MARK: Reducers

    /// 50,000 events into a transcript value (the pure reducer).
    func testReducerEventsIntoTranscriptValue() {
        let events = Self.events
        var seconds: [Double] = []
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTClockMetric(), XCTCPUMetric(), XCTMemoryMetric()], options: options) {
            let start = monotonicSeconds()
            var transcript = LocalTranscript(sessionId: "s1")
            transcript.apply(events)
            seconds.append(monotonicSeconds() - start)
            XCTAssertEqual(transcript.lastSeq, UInt64(events.count))
        }
        perf("reducer.value.\(events.count)events", median(seconds), "s")
    }

    /// A rewind on a 50,000-event transcript: to the start of the last few turns (what "Rewind" or
    /// "Edit" on a recent message does) and to the middle. Applying it is a tail cut plus undoing
    /// what the cut events changed on kept rows, so it costs the size of the undone part; replaying
    /// the whole log is printed beside it for scale.
    func testRewindOnALargeTranscript() {
        let events = Self.events
        let last = UInt64(events.count)
        var base = LocalTranscript(sessionId: "s1")
        base.apply(events)
        let replay = medianTime(runs: 3) {
            var transcript = LocalTranscript(sessionId: "s1")
            transcript.apply(events)
        }
        for (name, through) in [("recent", last - 200), ("middle", last / 2)] {
            var cut = 0
            var times: [Double] = []
            for _ in 0..<3 {
                // A transcript of its own (not a copy of `base`, whose rows would be copied on write).
                var transcript = LocalTranscript(sessionId: "s1")
                transcript.apply(events)
                let start = monotonicSeconds()
                transcript.apply(LocalEvent(sessionId: "s1", seq: last + 1, at: 0, body: .rewound(throughSeq: through)))
                times.append(monotonicSeconds() - start)
                cut = base.items.count - transcript.items.count
                XCTAssertTrue(transcript.items.allSatisfy { $0.seq <= through })
            }
            let seconds = median(times)
            perf("rewind.\(name).\(events.count)events.rowsCut\(cut)", seconds * 1000, "ms")
        }
        perf("rewind.replayWholeLog.\(events.count)events", replay * 1000, "ms")
    }

    /// 50,000 events through `LocalAgentStore.apply`, the path every notification takes, with
    /// a reader of this session, a reader of another session and a sidebar reader re-armed after
    /// each event.
    func testReducerEventsThroughStore() {
        let events = Self.events
        var times: [Double] = []
        for run in 0..<Self.storeRuns {
            let store = makeStore()
            store.apply(.event(LocalEvent(sessionId: "other", seq: 1, at: 0, body: .message(source: .user, text: "hi"))))
            let own = InvalidationCounter(async: false, read: { _ = store.transcript(for: "s1") })
            let other = InvalidationCounter(async: false, read: { _ = store.transcript(for: "other") })
            let sidebar = InvalidationCounter(async: false, read: { self.sidebarRead(store) })
            let start = monotonicSeconds()
            for event in events {
                store.apply(.event(event))
                own.rearmIfNeeded()
                other.rearmIfNeeded()
                sidebar.rearmIfNeeded()
            }
            times.append(monotonicSeconds() - start)
            XCTAssertEqual(store.transcript(for: "s1").lastSeq, UInt64(events.count))
            if run == 0 {
                perf("store.events.invalidations.ownTranscript", Double(own.count), "count")
                perf("store.events.invalidations.otherSessionTranscript", Double(other.count), "count")
                perf("store.events.invalidations.sidebar", Double(sidebar.count), "count")
            }
        }
        perf("store.events.\(events.count)events", median(times), "s")
        perf("store.events.perEvent", median(times) / Double(events.count) * 1e6, "us")
    }

    /// 2,000 `task.changed` (one second at 2,000/s) over 200 running tasks, with 500 sessions and
    /// 1,000 tasks on the board; every invalidation of the sidebar recomputes its groups.
    func testTaskChangedThroughStore() {
        var times: [Double] = []
        var sidebarCounts: [Double] = []
        var recompute: [Double] = []
        for _ in 0..<3 {
            let store = populated(sessions: 500, tasks: 1_000)
            let running = store.tasks.filter { $0.state.isActive }.sorted { $0.id < $1.id }.prefix(200)
            var updates: [LocalTaskInfo] = []
            for index in 0..<2_000 {
                var task = running[running.startIndex + index % running.count]
                task.cpu = Float(index % 97) / 3
                task.rss += UInt64(index)
                updates.append(task)
            }
            let sidebar = InvalidationCounter(async: false, read: { self.sidebarRead(store) }, recompute: { self.sidebarRecompute(store) })
            let transcriptReader = InvalidationCounter(async: false, read: { _ = store.transcript(for: "s1") })
            let start = monotonicSeconds()
            for task in updates {
                store.apply(.taskChanged(task))
                sidebar.rearmIfNeeded()
                transcriptReader.rearmIfNeeded()
            }
            times.append(monotonicSeconds() - start)
            sidebarCounts.append(Double(sidebar.count))
            recompute.append(sidebar.recomputeSeconds)
            XCTAssertEqual(transcriptReader.count, 0)
        }
        perf("store.taskChanged.2000.applyPlusSidebar", median(times), "s")
        perf("store.taskChanged.2000.sidebarInvalidations", median(sidebarCounts), "count")
        perf("store.taskChanged.2000.sidebarRecompute", median(recompute), "s")
    }

    /// 2,000 `session.changed` over 500 sessions; every sidebar invalidation recomputes its groups.
    func testSessionChangedThroughStore() {
        var times: [Double] = []
        var counts: [Double] = []
        for _ in 0..<3 {
            let store = populated(sessions: 500, tasks: 1_000)
            var sessions = PerfFixtures.sessions(count: 500)
            let sidebar = InvalidationCounter(async: false, read: { self.sidebarRead(store) }, recompute: { self.sidebarRecompute(store) })
            let start = monotonicSeconds()
            for index in 0..<2_000 {
                let slot = (index * 7919) % sessions.count
                sessions[slot].updatedAt += 10_000_000
                sessions[slot].state = index % 2 == 0 ? .running : .idle
                store.apply(.sessionChanged(sessions[slot]))
                sidebar.rearmIfNeeded()
            }
            times.append(monotonicSeconds() - start)
            counts.append(Double(sidebar.count))
        }
        perf("store.sessionChanged.2000.applyPlusSidebar", median(times), "s")
        perf("store.sessionChanged.2000.sidebarInvalidations", median(counts), "count")
    }

    // MARK: Streaming

    /// 6,000 deltas of 20 characters (200/s for 30 s) into a session with 2,000 rows, applied
    /// back to back: time per delta at the start and the end of the stream (growth means the live
    /// text is copied on every delta), and which readers each delta invalidates.
    func testStreamingDeltasThroughStore() {
        let chunk = "Apple Pay goes next "
        XCTAssertEqual(chunk.count, 20)
        var totals: [Double] = []
        var firsts: [Double] = []
        var lasts: [Double] = []
        for run in 0..<3 {
            let store = makeStore()
            for event in PerfFixtures.events(count: 2_000) { store.apply(.event(event)) }
            store.apply(.event(LocalEvent(sessionId: "s2", seq: 1, at: 0, body: .message(source: .user, text: "hi"))))
            let turnId = "t_live"
            store.apply(.event(LocalEvent(sessionId: "s1", seq: 2_001, at: 0, body: .turnStarted(turnId: turnId))))
            let own = InvalidationCounter(async: false, read: { _ = store.transcript(for: "s1") })
            let other = InvalidationCounter(async: false, read: { _ = store.transcript(for: "s2") })
            let sidebar = InvalidationCounter(async: false, read: { self.sidebarRead(store) })
            var perDelta: [Double] = []
            perDelta.reserveCapacity(6_000)
            let start = monotonicSeconds()
            for _ in 0..<6_000 {
                let t0 = monotonicSeconds()
                store.apply(.streamDelta(LocalStreamDelta(sessionId: "s1", turnId: turnId, text: chunk)))
                perDelta.append(monotonicSeconds() - t0)
                own.rearmIfNeeded()
                other.rearmIfNeeded()
                sidebar.rearmIfNeeded()
            }
            totals.append(monotonicSeconds() - start)
            firsts.append(median(Array(perDelta.prefix(500))))
            lasts.append(median(Array(perDelta.suffix(500))))
            XCTAssertEqual(store.transcript(for: "s1").live.first?.text.count, 6_000 * 20)
            if run == 0 {
                perf("stream.invalidations.ownTranscript.per6000", Double(own.count), "count")
                perf("stream.invalidations.otherSessionTranscript.per6000", Double(other.count), "count")
                perf("stream.invalidations.sidebar.per6000", Double(sidebar.count), "count")
            }
        }
        perf("stream.6000deltas.total", median(totals), "s")
        perf("stream.perDelta.first500.median", median(firsts) * 1e6, "us")
        perf("stream.perDelta.last500.median", median(lasts) * 1e6, "us")
    }

    /// The real pipeline: lines pushed into the transport at 200 deltas/s for 2 s, decoded by the
    /// client, consumed by the store. A transcript reader re-arms like a SwiftUI view and
    /// re-parses the live Markdown on every invalidation, as the live row's body does.
    func testStreamingPipelineRealTime() async throws {
        let captured = CapturedTransport()
        let daemon = DemoLocalDaemon(stepDelay: 0.01, tickInterval: nil)
        let store = LocalAgentStore.scripted {
            let transport = daemon.connect()
            captured.set(transport)
            return transport
        }
        store.connect(launchDaemon: false)
        await eventually("not loaded") { store.transcript(for: "ses_checkout").lastSeq == 19 }
        let transport = try XCTUnwrap(captured.transport)
        let lines = (0..<400).map { _ in
            try! LocalFrameEncoder.notification(method: LocalNotificationMethod.streamDelta,
                                                params: LocalStreamDelta(sessionId: "ses_checkout", turnId: "t1", text: "Apple Pay goes next "))
        }
        let reader = InvalidationCounter(async: true, read: { _ = store.transcript(for: "ses_checkout") }, recompute: {
            for stream in store.transcript(for: "ses_checkout").live { _ = MarkdownDocument.parse(stream.text) }
        })
        let other = InvalidationCounter(async: true, read: { _ = store.transcript(for: "ses_docs") })
        let sidebar = InvalidationCounter(async: true, read: { self.sidebarRead(store) }, recompute: { self.sidebarRecompute(store) })
        let mainStart = threadCPUSeconds()
        let processStart = processCPUSeconds()
        let wallStart = monotonicSeconds()
        await pushPaced(lines, perSecond: 200, into: transport)
        await eventually("deltas not applied") { (store.transcript(for: "ses_checkout").live.first?.text.count ?? 0) >= 400 * 20 }
        try await Task.sleep(for: .milliseconds(100))
        let wall = monotonicSeconds() - wallStart
        perf("pipeline.stream.400deltas.wall", wall, "s")
        perf("pipeline.stream.mainThreadCPU", threadCPUSeconds() - mainStart, "s")
        perf("pipeline.stream.processCPU", processCPUSeconds() - processStart, "s")
        perf("pipeline.stream.transcriptInvalidations", Double(reader.count), "count")
        perf("pipeline.stream.liveMarkdownReparse", reader.recomputeSeconds, "s")
        perf("pipeline.stream.otherSessionInvalidations", Double(other.count), "count")
        perf("pipeline.stream.sidebarInvalidations", Double(sidebar.count), "count")
        store.disconnect()
    }

    /// The real pipeline: 2,000 `task.changed` lines over 200 running tasks in one second, with
    /// the sidebar and the background-tasks page (1,000 tasks, 500 sessions) recomputed on each
    /// invalidation.
    func testTaskChangedPipelineRealTime() async throws {
        let captured = CapturedTransport()
        let daemon = DemoLocalDaemon(stepDelay: 0.01, tickInterval: nil)
        let store = LocalAgentStore.scripted {
            let transport = daemon.connect()
            captured.set(transport)
            return transport
        }
        store.connect(launchDaemon: false)
        await eventually("not loaded") { store.tasks.count == 6 }
        let transport = try XCTUnwrap(captured.transport)
        let sessions = PerfFixtures.sessions(count: 500)
        let tasks = PerfFixtures.tasks(count: 1_000, sessions: 500)
        for session in sessions { transport.push(try LocalFrameEncoder.notification(method: LocalNotificationMethod.sessionChanged, params: session)) }
        for task in tasks { transport.push(try LocalFrameEncoder.notification(method: LocalNotificationMethod.taskChanged, params: task)) }
        await eventually("tasks not loaded") { store.tasks.count == 1_006 && store.sessions.count == 505 }
        let running = tasks.filter { $0.state.isActive }.prefix(200)
        var lines: [String] = []
        for index in 0..<2_000 {
            var task = running[running.startIndex + index % running.count]
            task.cpu = Float(index % 97) / 3
            task.rss += UInt64(index)
            lines.append(try LocalFrameEncoder.notification(method: LocalNotificationMethod.taskChanged, params: task))
        }
        let last = running[running.startIndex + 1_999 % running.count].id
        let sidebar = InvalidationCounter(async: true, read: { self.sidebarRead(store) }, recompute: { self.sidebarRecompute(store) })
        let page = InvalidationCounter(async: true, read: { _ = store.tasks; _ = store.sessions }, recompute: {
            _ = TaskBoardModel.groups(tasks: store.tasks, sessions: store.sessions, filter: TaskFilter(), grouping: .session)
        })
        let mainStart = threadCPUSeconds()
        let processStart = processCPUSeconds()
        let wallStart = monotonicSeconds()
        await pushPaced(lines, perSecond: 2_000, into: transport)
        await eventually(timeout: 120, "updates not applied") { store.board[last]?.rss == tasks.first { $0.id == last }!.rss + 1_999 }
        try await Task.sleep(for: .milliseconds(100))
        perf("pipeline.tasks.2000updates.wall", monotonicSeconds() - wallStart, "s")
        perf("pipeline.tasks.mainThreadCPU", threadCPUSeconds() - mainStart, "s")
        perf("pipeline.tasks.processCPU", processCPUSeconds() - processStart, "s")
        perf("pipeline.tasks.sidebarInvalidations", Double(sidebar.count), "count")
        perf("pipeline.tasks.sidebarRecompute", sidebar.recomputeSeconds, "s")
        perf("pipeline.tasks.pageInvalidations", Double(page.count), "count")
        perf("pipeline.tasks.pageRecompute", page.recomputeSeconds, "s")
        store.disconnect()
    }

    // MARK: Derived view models

    func testSidebarDerivedModel() {
        let store = populated(sessions: 500, tasks: 1_000)
        let sessions = store.sessions
        perf("sidebar.sortedSessions.500", medianTime(runs: 21) { _ = store.sessions } * 1e3, "ms")
        perf("sidebar.groups.500", medianTime(runs: 21) { _ = SessionSidebarModel.groups(sessions: sessions, query: "") } * 1e3, "ms")
        perf("sidebar.groups.500.query", medianTime(runs: 21) { _ = SessionSidebarModel.groups(sessions: sessions, query: "payments 4") } * 1e3, "ms")
        perf("sidebar.activeCountBySession.1000tasks", medianTime(runs: 21) { _ = store.activeTaskCountBySession } * 1e3, "ms")
        perf("sidebar.activeCount.1000tasks", medianTime(runs: 21) { _ = store.activeTaskCount } * 1e3, "ms")
        perf("sidebar.collapseStateDecode", medianTime(runs: 21) {
            for _ in 0..<40 { _ = SidebarCollapseState(storage: #"{"collapsedFolders":["/a"],"expandedSessions":["ses_1"]}"#) }
        } * 1e3, "ms/40groups")
    }

    func testTaskBoardDerivedModel() {
        let store = populated(sessions: 500, tasks: 1_000)
        let tasks = store.tasks
        let sessions = store.sessions
        perf("tasks.groups.session.1000", medianTime(runs: 21) {
            _ = TaskBoardModel.groups(tasks: tasks, sessions: sessions, filter: TaskFilter(), grouping: .session)
        } * 1e3, "ms")
        perf("tasks.groups.kind.1000", medianTime(runs: 21) {
            _ = TaskBoardModel.groups(tasks: tasks, sessions: sessions, filter: TaskFilter(), grouping: .kind)
        } * 1e3, "ms")
        perf("tasks.groups.search.1000", medianTime(runs: 21) {
            _ = TaskBoardModel.groups(tasks: tasks, sessions: sessions, filter: TaskFilter(search: "3001"), grouping: .session)
        } * 1e3, "ms")
        perf("tasks.storeTasksArray.1000", medianTime(runs: 21) { _ = store.tasks } * 1e3, "ms")
    }

    // MARK: Decoding

    func testDecoding() throws {
        let events = PerfFixtures.events(count: 500)
        let toolResult = try XCTUnwrap(events.first { if case .toolResult = $0.body { return true }; return false })
        let eventLine = Data(try LocalFrameEncoder.notification(method: LocalNotificationMethod.event, params: toolResult).utf8)
        let deltaLine = Data(try LocalFrameEncoder.notification(method: LocalNotificationMethod.streamDelta,
                                                                params: LocalStreamDelta(sessionId: "s1", turnId: "t1", text: "Apple Pay goes next ")).utf8)
        let taskLine = Data(try LocalFrameEncoder.notification(method: LocalNotificationMethod.taskChanged,
                                                               params: PerfFixtures.tasks(count: 1, sessions: 1)[0]).utf8)
        let page = Data(try LocalFrameEncoder.response(id: 7, result: LocalEventsListResult(events: events, hasMore: true)).utf8)
        perf("decode.eventLine.bytes", Double(eventLine.count), "B")
        perf("decode.page500.bytes", Double(page.count), "B")

        func lineCost(_ line: Data) -> Double {
            medianTime(runs: 5) {
                for _ in 0..<500 { _ = LocalClient.decodeIncoming(line) }
            } / 500 * 1e6
        }
        perf("decode.eventLine.client", lineCost(eventLine), "us")
        perf("decode.deltaLine.client", lineCost(deltaLine), "us")
        perf("decode.taskLine.client", lineCost(taskLine), "us")
        perf("decode.eventLine.classifyOnly", medianTime(runs: 5) {
            for _ in 0..<500 { _ = try? LocalFrame.classify(eventLine) }
        } / 500 * 1e6, "us")
        perf("decode.eventLine.paramsOnly", medianTime(runs: 5) {
            for _ in 0..<500 { _ = try? LocalParams<LocalEvent>.decode(eventLine) }
        } / 500 * 1e6, "us")
        perf("decode.page500.result", medianTime(runs: 5) {
            _ = try? LocalResult<LocalEventsListResult>.decode(page)
        } * 1e3, "ms")
        perf("decode.page500.classifyPlusResult", medianTime(runs: 5) {
            _ = try? LocalFrame.classify(page)
            _ = try? LocalResult<LocalEventsListResult>.decode(page)
        } * 1e3, "ms")
    }

    // MARK: Markdown and rows

    func testMarkdownAndRowCosts() {
        let markdown = PerfFixtures.assistantMarkdown
        perf("markdown.parse.1.5KB", medianTime(runs: 21) { _ = MarkdownDocument.parse(markdown) } * 1e6, "us")
        _ = MarkdownRenderCache.blocks(for: markdown)
        perf("markdown.parse.1.5KB.cached", medianTime(runs: 21) { _ = MarkdownRenderCache.blocks(for: markdown) } * 1e6, "us")
        let blocks = MarkdownDocument.parse(markdown)
        perf("markdown.inlineAttributed.allBlocks", medianTime(runs: 21) {
            for block in blocks {
                switch block {
                case .paragraph(let text), .heading(_, let text): _ = MarkdownInline.attributed(text)
                case .list(_, _, let items):
                    for item in items {
                        for inner in item.blocks { if case .paragraph(let text) = inner { _ = MarkdownInline.attributed(text) } }
                    }
                default: break
                }
            }
        } * 1e6, "us")
        let code = String(repeating: "export async function createIntent(order: Order) { return stripe.create({ amount: 42 }) }\n", count: 11)
        perf("code.highlight.1KiB", medianTime(runs: 21) { _ = CodeHighlighting.attributed(code, language: "ts") } * 1e6, "us")
        _ = MarkdownRenderCache.highlighted(code, language: "ts")
        perf("code.highlight.1KiB.cached", medianTime(runs: 21) { _ = MarkdownRenderCache.highlighted(code, language: "ts") } * 1e6, "us")
        perf("tool.prettyJSON.args", medianTime(runs: 21) { _ = LocalAgentStyle.prettyJSON(["command": "pnpm vitest run src/lib/payments"]) } * 1e6, "us")
        for length in [4_000, 32_000, 120_000] {
            let live = String(String(repeating: markdown + "\n\n", count: length / markdown.count + 1).prefix(length))
            perf("markdown.parse.live.\(length)chars", medianTime(runs: 5) { _ = MarkdownDocument.parse(live) } * 1e3, "ms")
        }

        var transcript = LocalTranscript(sessionId: "s1")
        transcript.apply(Self.events)
        perf("transcript.changes.\(Self.events.count)", medianTime(runs: 5) { _ = transcript.changes } * 1e3, "ms")
        perf("transcript.pendingApprovals.\(Self.events.count)", medianTime(runs: 5) { _ = transcript.pendingApprovals } * 1e3, "ms")
        perf("transcript.latestTurnEnd.\(Self.events.count)", medianTime(runs: 5) {
            _ = transcript.items.last { if case .turnFinished = $0.kind { return true }; return false }
        } * 1e3, "ms")
    }

    /// A 30 s reply at 200 deltas/s (6,000 × 20 characters of Markdown with paragraphs, lists
    /// and code): the parse work of the live row per update, measured every 20th delta, for the
    /// whole text (what the row did) and for the unsettled part only (what it does now; the
    /// settled part is equal between updates and not evaluated again).
    func testLiveMarkdownRenderWork() {
        let source = String(repeating: PerfFixtures.assistantMarkdown + "\n\n", count: 120_000 / PerfFixtures.assistantMarkdown.count + 2)
        var chunks: [String] = []
        var rest = Substring(source)
        while chunks.count < 6_000 {
            chunks.append(String(rest.prefix(20)))
            rest = rest.dropFirst(20)
        }
        var stream = LocalLiveStream(key: .init(turnId: "t", agentPath: ["main"], channel: .text), text: "")
        var whole: [Double] = []
        var split: [Double] = []
        var settledMoves = 0
        var lastSettled = 0
        for (index, chunk) in chunks.enumerated() {
            stream.append(chunk)
            if stream.settledLength != lastSettled {
                settledMoves += 1
                lastSettled = stream.settledLength
                // The settled part is parsed once each time it moves.
                let start = monotonicSeconds()
                _ = MarkdownDocument.parse(String(stream.settledText))
                split.append(monotonicSeconds() - start)
            }
            guard index % 20 == 19 else { continue }
            var start = monotonicSeconds()
            _ = MarkdownDocument.parse(stream.text)
            whole.append(monotonicSeconds() - start)
            start = monotonicSeconds()
            _ = MarkdownDocument.parse(String(stream.unsettledText))
            split.append(monotonicSeconds() - start)
        }
        perf("live.render.wholeText.sampled300", whole.reduce(0, +), "s")
        perf("live.render.wholeText.last.median", median(Array(whole.suffix(20))) * 1e3, "ms")
        perf("live.render.split.sampled300PlusMoves", split.reduce(0, +), "s")
        perf("live.render.split.settledMoves", Double(settledMoves), "count")
        perf("live.render.split.unsettledChars.final", Double(stream.unsettledText.count), "chars")
    }

    // MARK: System integration

    func testSystemSnapshotCost() {
        let store = populated(sessions: 500, tasks: 1_000)
        for event in Self.events { store.apply(.event(event)) }
        perf("system.snapshot", medianTime(runs: 5) { _ = store.systemSnapshot } * 1e3, "ms")
        let snapshot = store.systemSnapshot
        perf("system.menuBarModel", medianTime(runs: 5) { _ = MenuBarModel.make(snapshot) } * 1e3, "ms")
        perf("system.spotlightChanges.unchanged", medianTime(runs: 5) {
            _ = SpotlightSessionRecord.changes(indexed: [:], sessions: snapshot.sessions)
        } * 1e3, "ms")
    }

    // MARK: Task output

    func testTaskOutputBufferAppend() {
        let chunk = String(repeating: "x", count: 1_023) + "\n"
        var buffer = TaskOutputBuffer()
        var offset: UInt64 = 0
        for _ in 0..<300 {
            offset += 1_024
            buffer.append(LocalTasksTailResult(text: chunk, nextOffset: offset))
        }
        perf("taskOutput.append.1KiB.fullBuffer", medianTime(runs: 50) {
            offset += 1_024
            buffer.append(LocalTasksTailResult(text: chunk, nextOffset: offset))
        } * 1e6, "us")
        perf("taskOutput.lines.fullBuffer", medianTime(runs: 11) { _ = buffer.lines(matching: "") } * 1e3, "ms")
    }

    // MARK: Hosted transcript

    /// One session with 2,000 rows (and, for comparison, 20) in an `NSHostingView`: first
    /// layout, then 300 deltas, each followed by a synchronous layout and display (what one
    /// display refresh costs while text streams in).
    func testHostedTranscriptRender() throws {
        for rows in [20, 2_000] {
            let (first, perDelta) = hostedRender(rows: rows)
            perf("hosted.firstLayout.\(rows)rows", first * 1e3, "ms")
            perf("hosted.perDelta.\(rows)rows.first100.median", median(Array(perDelta.prefix(100))) * 1e3, "ms")
            perf("hosted.perDelta.\(rows)rows.last100.median", median(Array(perDelta.suffix(100))) * 1e3, "ms")
        }
    }

    private func hostedRender(rows: Int) -> (Double, [Double]) {
        let store = makeStore()
        let session = LocalSessionInfo(id: "s1", title: "Perf", cwd: "/tmp", state: .running, model: "m", color: 1, lastSeq: 0, createdAt: 0, updatedAt: 0)
        store.apply(.sessionChanged(session))
        let events = PerfFixtures.events(count: rows)
        for event in events { store.apply(.event(event)) }
        store.apply(.event(LocalEvent(sessionId: "s1", seq: UInt64(events.count + 1), at: 0, body: .turnStarted(turnId: "t_live"))))
        // Without this only the loading placeholder would be measured.
        store.transcriptStates["s1"]?.markLoaded()
        let router = AppRouter()
        func root() -> some View {
            WorkbenchSessionView(store: store, session: session)
                .environment(router)
                .frame(width: 900, height: 700)
        }
        let host = NSHostingView(rootView: AnyView(root()))
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        let first = medianTime(runs: 1) { host.layoutSubtreeIfNeeded(); host.displayIfNeeded() }
        var perDelta: [Double] = []
        for _ in 0..<300 {
            store.apply(.streamDelta(LocalStreamDelta(sessionId: "s1", turnId: "t_live", text: "Apple Pay goes next ")))
            let start = monotonicSeconds()
            host.rootView = AnyView(root())
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            perDelta.append(monotonicSeconds() - start)
        }
        window.close()
        return (first, perDelta)
    }
}
#endif
