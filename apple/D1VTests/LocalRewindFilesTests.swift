#if os(macOS)
import XCTest
@testable import D1V

/// Rewinding files: the wire shapes, what the confirmation offers, and an older daemon.
final class LocalRewindFilesTests: XCTestCase {
    private let report = LocalFileRestoreReport(
        files: [LocalFileRestore(path: "/repo/a.swift", action: .restore), LocalFileRestore(path: "/repo/new.swift", action: .delete),
                LocalFileRestore(path: "/repo/gone.swift", action: .recreate)],
        skipped: [LocalFileSkip(path: "/repo/mine.swift", reason: .changedSince)], shellCommands: 2, backgroundTasks: 1)

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    private func object(_ value: some Encodable) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? NSDictionary)
    }

    // MARK: Wire

    func testParamsLeaveRestoreOutForTheConversation() throws {
        XCTAssertEqual(try object(LocalSessionsRewindParams(sessionId: "s", throughSeq: 4)), ["session_id": "s", "through_seq": 4])
        XCTAssertEqual(try object(LocalSessionsRewindParams(sessionId: "s", throughSeq: 4, restore: .both)),
                       ["session_id": "s", "through_seq": 4, "restore": "both"])
    }

    func testDecodesAPreviewWithKindsThisAppDoesNotKnow() throws {
        let preview = try decode(LocalSessionsRewindPreview.self, #"""
        {"through_seq":41,"conversation":true,"files":{"files":[{"path":"/r/a","action":"restore"},{"path":"/r/b","action":"merge"}],
         "skipped":[{"path":"/r/c","reason":"changed_since"},{"path":"/r/d","reason":"failed","message":"disk full"},{"path":"/r/e","reason":"locked"}],
         "shell_commands":2,"background_tasks":1,"other_tools":0}}
        """#)
        XCTAssertEqual(preview.files.files.map(\.action), [.restore, .unknown])
        XCTAssertEqual(preview.files.skipped.map(\.reason), [.changedSince, .failed, .unknown])
        XCTAssertEqual(FileRestoreText.reason(preview.files.skipped[1]), "disk full")
        XCTAssertTrue(preview.files.hasUnrecorded)
        XCTAssertEqual(preview.files.shellCommands, 2)
    }

    /// Every reason the daemon can give has its own words.
    func testEverySkipReasonIsKnownAndWorded() throws {
        let wire = ["changed_since", "changed_between", "split_turn", "content_missing", "outside_root", "symlink", "not_a_file", "in_use", "failed"]
        let reasons = try wire.map { try decode(LocalFileSkip.self, #"{"path":"/a","reason":"\#($0)"}"#) }
        XCTAssertFalse(reasons.contains { $0.reason == .unknown })
        XCTAssertEqual(Set(reasons.map(FileRestoreText.reason)).count, wire.count)
    }

    func testARewindResultWithAndWithoutFiles() throws {
        let plain = try decode(LocalSessionsRewindResult.self,
                               #"{"session_id":"s","seq":9,"at":5,"agent_path":["main"],"type":"rewound","through_seq":4}"#)
        XCTAssertEqual(plain.event.body, .rewound(throughSeq: 4))
        XCTAssertNil(plain.files, "an older daemon, or the conversation only")
        let both = try decode(LocalSessionsRewindResult.self, #"""
        {"session_id":"s","seq":9,"at":5,"agent_path":["main"],"type":"rewound","through_seq":4,
         "files":{"files":[{"path":"/r/a","action":"delete"}],"skipped":[],"shell_commands":0,"background_tasks":0,"other_tools":0}}
        """#)
        XCTAssertEqual(both.files?.count(.delete), 1)
        XCTAssertEqual(try JSONDecoder().decode(LocalSessionsRewindResult.self, from: JSONEncoder().encode(both)), both)
    }

    func testFilesRestoredEventBecomesARowThatALaterRewindTakesAway() throws {
        let event = try decode(LocalEvent.self, #"""
        {"session_id":"s","seq":3,"at":5,"agent_path":["main"],"type":"files_restored","restore_id":"r1","through_seq":1,"conversation":false,
         "report":{"files":[{"path":"/r/a","action":"restore"}],"skipped":[],"shell_commands":1,"background_tasks":0,"other_tools":0}}
        """#)
        XCTAssertEqual(try JSONDecoder().decode(LocalEvent.self, from: JSONEncoder().encode(event)), event)
        var transcript = LocalTranscript(sessionId: "s")
        transcript.apply([LocalEvent(sessionId: "s", seq: 1, at: 1, agentPath: ["main"], body: .message(source: .user, text: "one")),
                          LocalEvent(sessionId: "s", seq: 2, at: 2, agentPath: ["main"], body: .message(source: .user, text: "two")), event])
        XCTAssertEqual(transcript.items.map(\.seq), [1, 2, 3], "restoring files alone hides nothing")
        guard case .filesRestored(let restored) = transcript.items.last?.kind else { return XCTFail("no row") }
        XCTAssertEqual(restored.report.files.map(\.path), ["/r/a"])
        transcript.apply(LocalEvent(sessionId: "s", seq: 4, at: 6, agentPath: ["main"], body: .rewound(throughSeq: 1)))
        XCTAssertEqual(transcript.items.map(\.seq), [1])
    }

    // MARK: Confirmation

    func testTheConfirmationOffersFilesOnlyWhenSomeCanGoBack() {
        let known = RewindOptions(purpose: .rewind, files: .known(report))
        XCTAssertEqual(known.scopes, [.conversation, .files, .both])
        XCTAssertTrue(known.scopes.allSatisfy(known.isAvailable))
        XCTAssertNil(known.filesUnavailable)

        let nothing = RewindOptions(purpose: .rewind, files: .known(LocalFileRestoreReport(shellCommands: 1)))
        XCTAssertEqual(nothing.scopes.filter(nothing.isAvailable), [.conversation])
        XCTAssertNotNil(nothing.filesUnavailable)

        let onlySkipped = RewindOptions(purpose: .edit, files: .known(LocalFileRestoreReport(skipped: report.skipped)))
        XCTAssertEqual(onlySkipped.scopes.filter(onlySkipped.isAvailable), [.conversation])
        XCTAssertNotEqual(onlySkipped.filesUnavailable, nothing.filesUnavailable, "changed files that cannot go back are not `no files`")

        for files in [RewindOptions.Files.checking, .failed("timed out")] {
            let options = RewindOptions(purpose: .rewind, files: files)
            XCTAssertEqual(options.scopes.filter(options.isAvailable), [.conversation])
            XCTAssertNotNil(options.filesUnavailable)
        }
    }

    func testAnOlderDaemonOffersTheConversationAndSaysFilesStay() {
        let options = RewindOptions(purpose: .rewind, files: .unsupported)
        XCTAssertEqual(options.scopes, [.conversation])
        XCTAssertTrue(options.detail(.conversation).contains(
            String(localized: "The conversation goes back to just before this message, and the message is put back in the message field. Files the agent changed stay as they are.")))
        XCTAssertNil(options.report)
    }

    func testTheWordsCountEveryFileAndNameWhatIsNotRecorded() throws {
        let planned = FileRestoreText.planned(report)
        XCTAssertEqual(planned.components(separatedBy: " · ").count, 4, planned)
        let notice = try XCTUnwrap(FileRestoreText.unrecorded(report))
        XCTAssertTrue(notice.contains("2") && notice.contains("1"), notice)
        XCTAssertNil(FileRestoreText.unrecorded(LocalFileRestoreReport(files: report.files)))
        XCTAssertEqual(FileRestoreText.shown("/repo/src/a.swift", in: "/repo"), "src/a.swift")
        XCTAssertEqual(FileRestoreText.shown("/repository/a.swift", in: "/repo"), "/repository/a.swift")
        XCTAssertEqual(FileRestoreText.shown("/private/tmp/p/a", in: "/tmp/p"), "a")
    }

    // MARK: Store

    @MainActor
    private func connected(_ daemon: DemoLocalDaemon) async -> LocalAgentStore {
        let store = LocalAgentStore.scripted { daemon.connect() }
        store.connect(launchDaemon: false)
        await eventually { store.connection.isConnected && store.sessions.count == 5 }
        let id = DemoLocalDaemon.docsSession
        store.open(id)
        await eventually { store.session(id)?.state == .idle && store.transcript(for: id).lastSeq >= (store.session(id)?.lastSeq ?? .max) }
        return store
    }

    @MainActor
    func testFilesOnlyKeepsTheConversationAndBothTakesItBack() async throws {
        let daemon = DemoLocalDaemon(stepDelay: 0.01, tickInterval: nil, fileRewind: report)
        let store = await connected(daemon)
        let id = DemoLocalDaemon.docsSession
        let before = store.transcriptItems(for: id).count
        let first = try XCTUnwrap(store.transcriptItems(for: id).first { if case .message(.user, _) = $0.kind { return true }; return false })

        let preview = try await store.previewRewind(id, throughSeq: first.seq - 1)
        XCTAssertEqual(preview.files, report)
        XCTAssertEqual(store.transcriptItems(for: id).count, before)

        let files = try await store.rewindSession(id, throughSeq: first.seq - 1, scope: .files)
        XCTAssertEqual(files, report)
        XCTAssertEqual(store.transcriptItems(for: id).count, before + 1, "the conversation stays, with a row for the restore")

        let both = try await store.rewindSession(id, throughSeq: first.seq - 1, scope: .both)
        XCTAssertEqual(both, report)
        await eventually {
            store.transcriptItems(for: id).filter { $0.seq >= first.seq }.count == 1
        }
        guard case .filesRestored(let restored) = store.transcriptItems(for: id).last?.kind else { return XCTFail("no restore row") }
        XCTAssertTrue(restored.conversation)
        XCTAssertEqual(daemon.receivedParams(LocalMethod.sessionsRewind, as: LocalSessionsRewindParams.self).map(\.restore), [.files, .both])
    }

    @MainActor
    func testAnOlderDaemonDoesNotKnowThePreviewAndStillRewindsTheConversation() async throws {
        let daemon = DemoLocalDaemon(stepDelay: 0.01, tickInterval: nil, supportsFileRewind: false, fileRewind: report)
        let store = await connected(daemon)
        let id = DemoLocalDaemon.docsSession
        do {
            _ = try await store.previewRewind(id, throughSeq: 0)
            XCTFail("an older daemon has no preview")
        } catch {
            XCTAssertTrue(error.isMethodNotFound, "\(error)")
        }
        let first = try XCTUnwrap(store.transcriptItems(for: id).first { if case .message(.user, _) = $0.kind { return true }; return false })
        // Were files asked for all the same, the missing report tells the app they stayed.
        let files = try await store.rewindSession(id, throughSeq: first.seq - 1, scope: .both)
        XCTAssertNil(files)
        XCTAssertTrue(store.transcriptItems(for: id).allSatisfy { $0.seq < first.seq })
    }
}
#endif
