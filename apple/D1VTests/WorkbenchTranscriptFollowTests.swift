#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import D1V

/// The transcript follows its end only while the reader is there, and streaming thinking shows
/// as a three-line live preview that becomes a collapsed step when the thought ends.
final class WorkbenchTranscriptFollowTests: XCTestCase {
    private typealias Position = TranscriptFollow.Position

    /// A viewport of 600 points over `content` points, scrolled to `offset`.
    private func at(_ offset: CGFloat, content: CGFloat) -> Position {
        Position(offset: offset, maxOffset: content - 600, contentHeight: content)
    }

    // MARK: Follow / detach

    func testStreamingTextAtTheEndKeepsFollowing() {
        var follow = TranscriptFollow()
        // Text grows under a reader at the end: the offset stays until the next scroll to the end.
        follow.update(from: at(1400, content: 2000), to: at(1400, content: 2300), userIsScrolling: false)
        XCTAssertTrue(follow.isFollowing, "content growing below is not the reader scrolling away")
        follow.update(from: at(1400, content: 2300), to: at(1700, content: 2300), userIsScrolling: false)
        XCTAssertTrue(follow.isFollowing)
    }

    func testScrollingUpDetachesUntilBackAtTheEnd() {
        var follow = TranscriptFollow()
        // A trackpad gesture (reports a scroll phase).
        follow.update(from: at(1400, content: 2000), to: at(1200, content: 2000), userIsScrolling: true)
        XCTAssertFalse(follow.isFollowing)
        // More text streams in while detached: still detached, and nothing pulls the reader down.
        follow.update(from: at(1200, content: 2000), to: at(1200, content: 2600), userIsScrolling: false)
        XCTAssertFalse(follow.isFollowing)
        // Scrolling down part of the way does not follow yet.
        follow.update(from: at(1200, content: 2600), to: at(1800, content: 2600), userIsScrolling: true)
        XCTAssertFalse(follow.isFollowing)
        // Back at (or within the tolerance of) the end.
        follow.update(from: at(1800, content: 2600), to: at(2000 - TranscriptFollow.bottomTolerance, content: 2600), userIsScrolling: true)
        XCTAssertTrue(follow.isFollowing)
    }

    func testWheelScrollWithoutPhaseDetaches() {
        var follow = TranscriptFollow()
        // A mouse wheel or the scroller: the offset moves up, the content keeps its height.
        follow.update(from: at(1400, content: 2000), to: at(1300, content: 2000), userIsScrolling: false)
        XCTAssertFalse(follow.isFollowing)
    }

    func testShrinkingContentAtTheEndKeepsFollowing() {
        var follow = TranscriptFollow()
        // The live thought collapses into a step row: the content shrinks and the offset is clamped.
        follow.update(from: at(1400, content: 2000), to: at(1100, content: 1700), userIsScrolling: false)
        XCTAssertTrue(follow.isFollowing)
    }

    func testShortContentAlwaysFollows() {
        var follow = TranscriptFollow()
        follow.update(from: at(0, content: 2000), to: at(0, content: 300), userIsScrolling: true)
        XCTAssertTrue(follow.isFollowing)
    }

    func testResumeAfterSendingFollowsAgain() {
        var follow = TranscriptFollow()
        follow.update(from: at(1400, content: 2000), to: at(200, content: 2000), userIsScrolling: true)
        XCTAssertFalse(follow.isFollowing)
        follow.resume()
        XCTAssertTrue(follow.isFollowing)
    }

    /// The real scroll view: scrolling it up by hand detaches, rows added at the end do not, and
    /// scrolling back down follows again.
    @MainActor
    func testScrollViewFeedsTheFollowState() async throws {
        try await checkScrollViewFeedsTheFollowState(legacy: false)
    }

    /// The same through the macOS 14 probe on the enclosing `NSScrollView`.
    @MainActor
    func testLegacyScrollProbeFeedsTheFollowState() async throws {
        try await checkScrollViewFeedsTheFollowState(legacy: true)
    }

    @MainActor
    private func checkScrollViewFeedsTheFollowState(legacy: Bool) async throws {
        let model = FollowHarnessModel()
        let host = ComposerViewHost(FollowHarness(model: model, legacy: legacy), size: NSSize(width: 400, height: 300))
        defer { host.close() }
        await host.settle()
        let scrollView = try XCTUnwrap(host.views(NSScrollView.self).first)
        func scroll(toY y: CGFloat) async {
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            await host.settle()
        }
        let documentHeight = { scrollView.documentView?.frame.height ?? 0 }
        await scroll(toY: documentHeight() - scrollView.contentView.bounds.height)
        XCTAssertTrue(model.follow.isFollowing)

        await scroll(toY: 100)
        XCTAssertFalse(model.follow.isFollowing, "scrolled up by hand")
        model.rows += 20
        await host.settle()
        XCTAssertFalse(model.follow.isFollowing, "new rows do not pull a reader who scrolled up")

        await scroll(toY: documentHeight() - scrollView.contentView.bounds.height)
        XCTAssertTrue(model.follow.isFollowing, "back at the end")
        model.rows += 20
        await host.settle()
        XCTAssertTrue(model.follow.isFollowing, "rows added under a reader at the end keep it following")
    }

    // MARK: Rows added while scrolling up

    func testWindowGrowsUpwardsAndStaysOnItsFirstRow() {
        var ids = (1...40).map { UInt64($0 * 2) }
        var window = TranscriptWindow()
        XCTAssertEqual(window.start(in: ids), 28)
        window.extend(in: ids)
        XCTAssertEqual(window.start(in: ids), 16)
        ids.append(82)
        XCTAssertEqual(window.start(in: ids), 16, "a new row at the end drops none at the top")
        ids.insert(contentsOf: [0, 1], at: 0)
        XCTAssertEqual(ids[window.start(in: ids)], 34, "an earlier page changes nothing on screen")
        ids[18] = 33
        XCTAssertEqual(ids[window.start(in: ids)], 33, "the first row took earlier steps in")
        window.trim(in: ids)
        XCTAssertEqual(ids[window.start(in: ids)], 33, "few rows: all stay")
        ids += (50...100).map { UInt64($0 * 2) }
        window.trim(in: ids)
        XCTAssertEqual(ids.count - window.start(in: ids), TranscriptWindow.batch)
        XCTAssertEqual(TranscriptWindow().start(in: []), 0)
    }

    /// Scrolling up through rows of very different heights moves by exactly what the wheel said,
    /// also when rows are added above, and nothing moves once the wheel stops.
    @MainActor
    func testScrollingUpNeverMovesByItself() async throws {
        let store = LocalAgentStore.scripted { ScriptedLocalTransport() }
        let session = LocalSessionInfo(id: "s1", title: "x", cwd: "/tmp", state: .idle, model: "m", color: 1, lastSeq: 0, createdAt: 0, updatedAt: 0)
        store.apply(.sessionChanged(session))
        var seq: UInt64 = 0
        func add(_ body: LocalEventBody) {
            seq += 1
            store.apply(.event(LocalEvent(sessionId: "s1", seq: seq, at: LocalMillis(seq), body: body)))
        }
        for turn in 0..<14 {
            add(.message(source: .user, text: "Question \(turn)"))
            add(.turnStarted(turnId: "t\(turn)"))
            let lines = turn % 3 == 0 ? 40 : 2
            add(.assistantText(turnId: "t\(turn)", text: (0..<lines).map { "- Point \($0) of answer \(turn), long enough to wrap onto a second line here." }.joined(separator: "\n")))
            add(.turnFinished(turnId: "t\(turn)", outcome: .completed, wrapUp: nil, usage: LocalUsage()))
        }
        store.transcriptStates["s1"]?.markLoaded()
        let host = ComposerViewHost(WorkbenchSessionView(store: store, session: session), size: NSSize(width: 460, height: 700))
        defer { host.close() }
        try await Task.sleep(for: .milliseconds(200))
        let scroll = try XCTUnwrap(host.views(NSScrollView.self).max { $0.frame.height < $1.frame.height })
        let height = { scroll.documentView?.frame.height ?? 0 }
        let fromEnd = { height() - scroll.contentView.bounds.minY }
        XCTAssertEqual(fromEnd(), scroll.contentView.bounds.height, accuracy: 1, "opens at the end")

        let first = height()
        var expected = fromEnd()
        var addedBelow = false
        while expected + 90 < height() {
            if !addedBelow, expected > first / 2 {
                // A new question while reading further up: only the end gets longer.
                addedBelow = true
                let before = (offset: scroll.contentView.bounds.minY, height: height())
                add(.message(source: .user, text: "One more question"))
                try await Task.sleep(for: .milliseconds(200))
                XCTAssertGreaterThan(height(), before.height, "no row above was dropped for it")
                XCTAssertEqual(scroll.contentView.bounds.minY, before.offset, accuracy: 1)
                expected = fromEnd()
            }
            let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 90, wheel2: 0, wheel3: 0))
            scroll.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
            expected += 90
            // The wheel takes effect with the next frame.
            let deadline = ContinuousClock.now + .seconds(1)
            while abs(fromEnd() - expected) > 1, .now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            for _ in 0..<4 {
                try await Task.sleep(for: .milliseconds(10))
                guard abs(fromEnd() - expected) <= 1 else {
                    return XCTFail("moved by itself: \(fromEnd()) from the end, not \(expected), of \(height())")
                }
            }
        }
        XCTAssertTrue(addedBelow)
        XCTAssertGreaterThan(height(), first + 500, "the rows above were added on the way")
    }

    /// The scroll bar or the Home key can reach the top in one step: rows are added there too,
    /// each time, until the first one is there.
    @MainActor
    func testJumpingToTheTopLoadsTheRowsAbove() async throws {
        let store = LocalAgentStore.scripted { ScriptedLocalTransport() }
        let session = LocalSessionInfo(id: "s1", title: "x", cwd: "/tmp", state: .idle, model: "m", color: 1, lastSeq: 0, createdAt: 0, updatedAt: 0)
        store.apply(.sessionChanged(session))
        for seq in UInt64(1)...60 {
            store.apply(.event(LocalEvent(sessionId: "s1", seq: seq, at: LocalMillis(seq), body: .message(
                source: .user, text: (0..<6).map { "Line \($0) of question \(seq)" }.joined(separator: "\n")))))
        }
        store.transcriptStates["s1"]?.markLoaded()
        let host = ComposerViewHost(WorkbenchSessionView(store: store, session: session), size: NSSize(width: 460, height: 700))
        defer { host.close() }
        try await Task.sleep(for: .milliseconds(200))
        let scroll = try XCTUnwrap(host.views(NSScrollView.self).max { $0.frame.height < $1.frame.height })
        let height = { scroll.documentView?.frame.height ?? 0 }
        // 60 rows, 12 at a time.
        for jump in 1...4 {
            let before = height()
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            let deadline = ContinuousClock.now + .seconds(3)
            while height() <= before + 100, .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertGreaterThan(height(), before + 100, "jump \(jump)")
            // At once the second time: leaving the top and coming back can be one update for SwiftUI.
            if jump != 2 { try await Task.sleep(for: .milliseconds(300)) }
        }
    }

    /// Opening a card after scrolling up leaves the page where it is.
    @MainActor
    func testOpeningACardDoesNotMoveThePage() async throws {
        try await checkOpeningACard(wheel: true)
    }

    /// As AppKit reports dragging the scroller.
    @MainActor
    func testOpeningACardDoesNotMoveThePageAfterDraggingTheScroller() async throws {
        try await checkOpeningACard(wheel: false)
    }

    @MainActor
    private func checkOpeningACard(wheel: Bool) async throws {
        ComposerViewHost.enableAccessibilityTree(true)
        defer { ComposerViewHost.enableAccessibilityTree(false) }
        let store = LocalAgentStore.scripted { ScriptedLocalTransport() }
        let session = LocalSessionInfo(id: "s1", title: "x", cwd: "/tmp", state: .idle, model: "m", color: 1, lastSeq: 0, createdAt: 0, updatedAt: 0)
        store.apply(.sessionChanged(session))
        var seq: UInt64 = 0
        func add(_ body: LocalEventBody) {
            seq += 1
            store.apply(.event(LocalEvent(sessionId: "s1", seq: seq, at: LocalMillis(seq), body: body)))
        }
        let long = (0..<8).map { "Line \($0)" }.joined(separator: "\n")
        for _ in 0..<4 { add(.message(source: .user, text: long)) }
        add(.turnStarted(turnId: "t"))
        for id in ["a", "b", "c"] {
            add(.toolCall(turnId: "t", callId: id, name: "edit", arguments: .object(["path": .string("\(id).txt")])))
            add(.toolResult(turnId: "t", callId: id, status: .ok, output: "", detail: nil))
        }
        for _ in 0..<5 { add(.message(source: .user, text: long)) }
        store.transcriptStates["s1"]?.markLoaded()
        let host = ComposerViewHost(WorkbenchSessionView(store: store, session: session), size: NSSize(width: 460, height: 700))
        defer { host.close() }
        try await Task.sleep(for: .milliseconds(300))
        let scroll = try XCTUnwrap(host.views(NSScrollView.self).max { $0.frame.height < $1.frame.height })
        let height = { scroll.documentView?.frame.height ?? 0 }
        if !wheel {
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.contentView.bounds.minY - 720))
            scroll.reflectScrolledClipView(scroll.contentView)
            NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
            try await Task.sleep(for: .milliseconds(200))
        }
        for _ in 0..<(wheel ? 8 : 0) {
            let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 90, wheel2: 0, wheel3: 0))
            scroll.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
            try await Task.sleep(for: .milliseconds(100))
        }
        let before = (offset: scroll.contentView.bounds.minY, height: height())
        let card = try XCTUnwrap(host.element { $0.contains("3 edits") })
        XCTAssertTrue(host.window.contentLayoutRect.contains(card.frame), "the card is in view: \(card.frame)")
        await host.click(card)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertGreaterThan(height(), before.height + 40, "the card opened")
        XCTAssertEqual(scroll.contentView.bounds.minY, before.offset, accuracy: 1)
    }

    // MARK: Live thinking preview

    func testPreviewTailKeepsTheLastLines() {
        let lines = (1...20).map { "line \($0)" }
        let tail = LiveReasoningPreview.tail(of: lines.joined(separator: "\n") + "\n\n")
        XCTAssertEqual(tail.split(separator: "\n").map(String.init), Array(lines.suffix(LiveReasoningPreview.maxLines)))
        XCTAssertFalse(tail.hasSuffix("\n"), "trailing blank lines would leave the box empty")
        XCTAssertEqual(LiveReasoningPreview.tail(of: "short"), "short")
        XCTAssertEqual(LiveReasoningPreview.tail(of: ""), "")
    }

    func testPreviewTailIsBoundedForLongText() {
        let text = String(repeating: "word ", count: 20_000) + "END"
        let tail = LiveReasoningPreview.tail(of: text)
        XCTAssertLessThanOrEqual(tail.count, LiveReasoningPreview.maxCharacters)
        XCTAssertTrue(tail.hasSuffix("END"))
    }

    @MainActor
    private func height(_ view: some View, width: CGFloat = 400) -> CGFloat {
        let hosting = NSHostingView(rootView: view.frame(width: width).fixedSize(horizontal: false, vertical: true))
        return hosting.fittingSize.height
    }

    @MainActor
    private func state(_ events: [LocalEventBody], thought: String? = nil) -> LocalTranscriptState {
        let state = LocalTranscriptState(sessionId: "s1")
        state.apply(events.enumerated().map { index, body in
            LocalEvent(sessionId: "s1", seq: UInt64(index + 1), at: LocalMillis(index + 1) * 1000, agentPath: ["main"], body: body)
        })
        if let thought { state.apply(LocalStreamDelta(sessionId: "s1", turnId: "t1", channel: .reasoning, text: thought)) }
        return state
    }

    /// Thoughts and tools take turns several times a second: every form of the live line is as
    /// tall as the others and as the finished group, so nothing jumps.
    @MainActor
    func testTheLiveLineKeepsItsHeight() throws {
        let long = String(repeating: "Considering one more option before choosing. ", count: 200)
        let alone = state([.turnStarted(turnId: "t1")], thought: long)
        let key = try XCTUnwrap(alone.transcript.live.first?.key)
        let line = height(LiveLine(label: "Thinking", since: 0))
        XCTAssertEqual(height(LiveReasoningRow(state: alone, key: key, since: 0)), line, accuracy: 0.5)

        let steps = state([.turnStarted(turnId: "t1"), .reasoning(turnId: "t1", text: "Look."),
                           .toolCall(turnId: "t1", callId: "c1", name: "shell", arguments: ["command": "ls"])])
        func row(_ state: LocalTranscriptState, isLive: Bool) -> CGFloat {
            height(StepGroupRow(items: state.items[1...], previousAt: 0, isLive: isLive, state: state, sessionTitle: { _ in nil }))
        }
        XCTAssertEqual(row(steps, isLive: true), line, accuracy: 0.5, "running a command")
        steps.apply([LocalEvent(sessionId: "s1", seq: 4, at: 4000, agentPath: ["main"],
                                body: .toolResult(turnId: "t1", callId: "c1", status: .ok, output: "", detail: nil))])
        steps.apply(LocalStreamDelta(sessionId: "s1", turnId: "t1", channel: .reasoning, text: long))
        XCTAssertEqual(row(steps, isLive: true), line, accuracy: 0.5, "thinking after it")
        XCTAssertEqual(row(steps, isLive: false), line, accuracy: 0.5, "finished")
    }

    @MainActor
    func testTheLivePhaseFollowsTheMainAgentsStreams() {
        let live = state([.turnStarted(turnId: "t1")])
        XCTAssertEqual(live.livePhase, .waiting)
        live.apply(LocalStreamDelta(sessionId: "s1", turnId: "t1", channel: .reasoning, text: "Hm"))
        XCTAssertEqual(live.livePhase, .thinking)
        XCTAssertEqual(live.liveThought(), "Hm")
        live.apply([LocalEvent(sessionId: "s1", seq: 2, at: 2000, agentPath: ["main"], body: .reasoning(turnId: "t1", text: "Hm"))])
        XCTAssertEqual(live.livePhase, .waiting)
        live.apply(LocalStreamDelta(sessionId: "s1", turnId: "t1", channel: .text, text: "Yes"))
        XCTAssertEqual(live.livePhase, .writing)
    }

    func testTheHeadlineIsTheLatestFinishedSentence() {
        XCTAssertNil(LiveReasoningPreview.headline(of: "Still going on about main.dart"))
        XCTAssertEqual(LiveReasoningPreview.headline(of: "I read main.dart 2.0.7 first. Then I che"), "I read main.dart 2.0.7 first.")
        XCTAssertEqual(LiveReasoningPreview.headline(of: "**Checking the `login` page**\n\nIt sh"), "Checking the login page")
        XCTAssertEqual(LiveReasoningPreview.headline(of: "先看登录页的错误映射。再看"), "先看登录页的错误映射。")
        XCTAssertEqual(LiveReasoningPreview.headline(of: "The plan is simple.\n1. Re"), "The plan is simple.")
    }

    // MARK: Collapse when the thought ends

    func testEndedThoughtLeavesTheLiveAreaForACollapsedStepWithItsFullText() throws {
        let sid = "s1"
        func ev(_ seq: UInt64, _ body: LocalEventBody) -> LocalEvent {
            LocalEvent(sessionId: sid, seq: seq, at: LocalMillis(seq) * 1000, agentPath: ["main"], body: body)
        }
        let thought = (1...30).map { "thought line \($0)" }.joined(separator: "\n")
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply(ev(1, .turnStarted(turnId: "t1")))
        for line in thought.split(separator: "\n", omittingEmptySubsequences: false) {
            transcript.apply(LocalStreamDelta(sessionId: sid, turnId: "t1", channel: .reasoning, text: String(line) + "\n"))
        }
        XCTAssertEqual(transcript.live.map(\.key.channel), [.reasoning], "streaming: shown in the live preview")

        transcript.apply(ev(2, .reasoning(turnId: "t1", text: thought)))
        XCTAssertTrue(transcript.live.isEmpty, "ended: the live preview goes away")
        let segment = try XCTUnwrap(transcript.segments.last)
        XCTAssertTrue(segment.isStepGroup, "the thought is a step of the collapsed group")
        let group = LocalStepGroup(items: transcript.items[segment.range], previousAt: nil)
        guard case .reasoning(_, let text)? = group.steps.first?.item.kind else { return XCTFail("no thought step") }
        XCTAssertEqual(text, thought, "expanding the step shows the whole thought")
    }
}
@MainActor @Observable
private final class FollowHarnessModel {
    var rows = 60
    var follow = TranscriptFollow()
    var userIsScrolling = false
}

private struct FollowHarness: View {
    @Bindable var model: FollowHarnessModel
    let legacy: Bool

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(0..<model.rows, id: \.self) { Text(verbatim: "Row \($0)").frame(height: 20) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .transcriptFollowProbe($model.follow, userIsScrolling: $model.userIsScrolling, legacy: legacy)
        }
        .trackingTranscriptFollow($model.follow, userIsScrolling: $model.userIsScrolling, legacy: legacy)
    }
}
#endif
