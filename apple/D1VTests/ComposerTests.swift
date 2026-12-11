#if os(macOS)
import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import D1V

/// The composer's wire types: attachments and mentions, file search, custom commands, fork,
/// side questions, subtasks and compaction.
final class ComposerProtocolTests: XCTestCase {
    private func json(_ value: some Encodable) throws -> [String: Any] {
        let data = try LocalFrameEncoder.makeEncoder().encode(value)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(text.utf8))
    }

    func testSendParamsCarryAttachmentsAndMentionsOnlyWhenPresent() throws {
        let plain = try json(LocalSessionsSendParams(sessionId: "s", text: "hi"))
        XCTAssertEqual(Set(plain.keys), ["session_id", "text", "delivery"], "an older daemon sees the same request as before")

        let params = LocalSessionsSendParams(
            sessionId: "s", text: "look @src/parser.rs @Helper", delivery: .steer,
            attachments: [LocalAttachment(path: "/tmp/shot.png", name: "shot.png", mime: "image/png", kind: .image),
                          LocalAttachment(path: "/tmp/data.csv", name: "data.csv", kind: .file)],
            mentions: [.file(path: "src/parser.rs"), .session(sessionId: "ses_2", title: "Helper")])
        let object = try json(params)
        XCTAssertEqual(object["delivery"] as? String, "steer")
        let attachments = try XCTUnwrap(object["attachments"] as? [[String: Any]])
        XCTAssertEqual(attachments[0]["kind"] as? String, "image")
        XCTAssertEqual(attachments[0]["mime"] as? String, "image/png")
        XCTAssertNil(attachments[1]["mime"], "no mime for a plain file")
        XCTAssertNil(attachments[0]["size"], "the size is the daemon's to fill in")
        let mentions = try XCTUnwrap(object["mentions"] as? [[String: Any]])
        XCTAssertEqual(mentions[0] as NSDictionary, ["kind": "file", "path": "src/parser.rs"])
        XCTAssertEqual(mentions[1] as NSDictionary, ["kind": "session", "session_id": "ses_2", "title": "Helper"])

        let roundTrip = try JSONDecoder().decode(LocalSessionsSendParams.self, from: LocalFrameEncoder.makeEncoder().encode(params))
        XCTAssertEqual(roundTrip, params)
        // Empty text with an attachment is a valid message.
        let empty = try decode(LocalSessionsSendParams.self, #"{"session_id":"s","attachments":[{"path":"/a.pdf","name":"a.pdf","kind":"pdf"}]}"#)
        XCTAssertEqual(empty.text, "")
        XCTAssertEqual(empty.attachments.first?.kind, .pdf)
    }

    func testMessageEventCarriesAttachmentsAndMentions() throws {
        let line = #"""
        {"session_id":"s","seq":3,"at":1,"agent_path":["main"],"type":"message","source":{"kind":"user"},"text":"see",
         "attachments":[{"path":"/home/attachments/s/ab12.png","name":"shot.png","mime":"image/png","kind":"image","size":12345}],
         "mentions":[{"kind":"file","path":"src/a.rs"},{"kind":"session","session_id":"ses_9","title":"Helper"},{"kind":"url","url":"x"}]}
        """#
        let event = try decode(LocalEvent.self, line)
        guard case let .message(source, text, extras) = event.body else { return XCTFail("expected a message") }
        XCTAssertEqual(source, .user)
        XCTAssertEqual(text, "see")
        XCTAssertEqual(extras.attachments, [LocalAttachment(path: "/home/attachments/s/ab12.png", name: "shot.png", mime: "image/png", kind: .image, size: 12345)])
        XCTAssertEqual(extras.mentions, [.file(path: "src/a.rs"), .session(sessionId: "ses_9", title: "Helper"), .unknown(kind: "url")])

        // The daemon's resolution of mentions.
        let resolved = try decode(LocalEvent.self, #"""
        {"session_id":"s","seq":4,"at":1,"agent_path":["main"],"type":"message","source":{"kind":"user"},"text":"x",
         "mentions":[{"kind":"file","path":"a.rs","resolved_path":"/p/a.rs","exists":false},{"kind":"session","session_id":"ses_9","title":"Helper","state":"idle"}]}
        """#)
        guard case let .message(_, _, resolvedExtras) = resolved.body else { return XCTFail("expected a message") }
        XCTAssertEqual(resolvedExtras.mentions, [.file(path: "a.rs", resolvedPath: "/p/a.rs", exists: false),
                                                 .session(sessionId: "ses_9", title: "Helper", state: .idle)])
        XCTAssertEqual(resolvedExtras.mentions[0].label, "a.rs")

        // A plain message has no extras and encodes without the keys.
        let plain = LocalEvent(sessionId: "s", seq: 1, at: 0, body: .message(source: .user, text: "hi"))
        let object = try json(plain)
        XCTAssertNil(object["attachments"])
        XCTAssertNil(object["mentions"])
        let decoded = try JSONDecoder().decode(LocalEvent.self, from: LocalFrameEncoder.makeEncoder().encode(event))
        XCTAssertEqual(decoded.body, event.body, "the extras survive a round trip, except mentions this client does not know")
    }

    func testSessionInfoLinksAndCreateReportTo() throws {
        let info = try decode(LocalSessionInfo.self, #"""
        {"id":"ses_2","title":"why sqlite?","cwd":"/p","state":"running","preset":"read_only","engine":"native","model":"m","color":1,
         "last_seq":0,"created_at":1,"updated_at":2,"side_of":"ses_1","forked_from":"ses_0","report_to":"ses_7"}
        """#)
        XCTAssertEqual(info.sideOf, "ses_1")
        XCTAssertEqual(info.forkedFrom, "ses_0")
        XCTAssertEqual(info.reportTo, "ses_7")
        XCTAssertEqual(info.originNoteSeq, 1, "a linked subtask's note is its first event")
        let side = try decode(LocalSessionInfo.self, #"""
        {"id":"ses_3","title":"q","cwd":"/p","state":"idle","preset":"read_only","engine":"native","model":"m","color":1,
         "last_seq":9,"created_at":1,"updated_at":2,"side_of":"ses_1","seeded_through":7}
        """#)
        XCTAssertEqual(side.seededThrough, 7)
        XCTAssertEqual(side.originNoteSeq, 8, "the note for the model follows the copied history")
        XCTAssertEqual(LocalSessionInfo(id: "x", title: "t", cwd: "/", state: .idle, model: "m", color: 0, lastSeq: 0, createdAt: 0, updatedAt: 0,
                                        reportTo: "p").originNoteSeq, 1)
        XCTAssertTrue(info.isSide)
        let older = try decode(LocalSessionInfo.self, #"""
        {"id":"ses_2","title":"t","cwd":"/p","state":"idle","preset":"ask","engine":"native","model":"m","color":1,"last_seq":0,"created_at":1,"updated_at":2}
        """#)
        XCTAssertNil(older.sideOf)
        XCTAssertFalse(older.isSide)

        XCTAssertNil(try json(LocalSessionsCreateParams(cwd: "/p"))["report_to"])
        XCTAssertEqual(try json(LocalSessionsCreateParams(cwd: "/p", reportTo: "ses_1"))["report_to"] as? String, "ses_1")
    }

    func testNewMethodParamsAndResults() throws {
        XCTAssertEqual(try json(LocalFilesSearchParams(cwd: "/p", query: "pars")) as NSDictionary, ["cwd": "/p", "query": "pars", "limit": 50])
        let result = try decode(LocalFilesSearchResult.self, #"{"items":[{"path":"src/parser.rs","kind":"file"},{"path":"src/parse/","kind":"dir"}],"truncated":true}"#)
        XCTAssertEqual(result.items.map(\.name), ["parser.rs", "parse"])
        XCTAssertEqual(result.items.map(\.isDirectory), [false, true])
        XCTAssertEqual(result.items.map(\.parent), ["src/", "src/"])
        XCTAssertTrue(result.truncated)

        let commands = try decode(LocalCommandsListResult.self, #"""
        {"commands":[{"name":"review","description":"Review the diff","argument_hint":"[path]","source":"project","path":"/p/.claude/commands/review.md"},
                     {"name":"git:log","source":"user"}]}
        """#).commands
        XCTAssertEqual(commands[0], LocalCustomCommand(name: "review", description: "Review the diff", argumentHint: "[path]", source: .project,
                                                       path: "/p/.claude/commands/review.md"))
        XCTAssertEqual(commands[1].description, "")
        XCTAssertEqual(commands[1].source, .user)
        XCTAssertEqual(try json(LocalCommandsExpandParams(cwd: "/p", name: "review", arguments: "src/")) as NSDictionary,
                       ["cwd": "/p", "name": "review", "arguments": "src/"])
        XCTAssertEqual(try decode(LocalCommandsExpandResult.self, #"{"text":"Review src/"}"#).text, "Review src/")

        XCTAssertEqual(try json(LocalSessionsForkParams(sessionId: "s")) as NSDictionary, ["session_id": "s"])
        XCTAssertEqual(try json(LocalSessionsSideParams(sessionId: "s", text: "why?")) as NSDictionary, ["session_id": "s", "text": "why?"])
        XCTAssertTrue(LocalMethod.filesSearch == "files.search" && LocalMethod.sessionsSide == "sessions.side" && LocalMethod.sessionsCompact == "sessions.compact")
    }

    func testMessageExtrasReachTheTranscriptRow() {
        var transcript = LocalTranscript(sessionId: "s")
        let extras = LocalMessageExtras(attachments: [LocalAttachment(path: "/a.png", name: "a.png", mime: "image/png", kind: .image, size: 3)],
                                        mentions: [.file(path: "src/")])
        transcript.apply([
            LocalEvent(sessionId: "s", seq: 1, at: 0, body: .message(source: .user, text: "", extras: extras)),
            LocalEvent(sessionId: "s", seq: 2, at: 0, body: .message(source: .user, text: "plain")),
        ])
        XCTAssertEqual(transcript.items.count, 2)
        XCTAssertEqual(transcript.items[0].extras, extras)
        XCTAssertNil(transcript.items[1].extras)
        guard case let .message(_, text) = transcript.items[0].kind else { return XCTFail("expected a message row") }
        XCTAssertEqual(text, "", "a message can be attachments only")
    }

    func testSideSessionsAreNotSessionsOfTheirOwn() {
        func session(_ id: String, updated: LocalMillis, sideOf: String? = nil, state: LocalSessionState = .idle) -> LocalSessionInfo {
            LocalSessionInfo(id: id, title: id, cwd: "/p", state: state, model: "m", color: 0, lastSeq: 0, createdAt: updated,
                             updatedAt: updated, sideOf: sideOf)
        }
        let directory = LocalSessionDirectory([
            session("main", updated: 1), session("side1", updated: 5, sideOf: "main"), session("side2", updated: 3, sideOf: "main"),
            session("old", updated: 4, sideOf: "main", state: .archived), session("other", updated: 2),
        ])
        XCTAssertEqual(directory.sorted.map(\.id), ["other", "main"], "the sidebar and the task page never list side sessions")
        XCTAssertEqual(directory.sideSessions(of: "main").map(\.id), ["side2", "side1"], "oldest first, archived ones closed")
        let groups = SessionSidebarModel.groups(sessions: directory.sorted)
        XCTAssertEqual(groups.flatMap(SessionSidebarModel.allIds).sorted(), ["main", "other"])
    }
}

/// When the `/` and `@` menus open and what they hold.
final class ComposerTriggerTests: XCTestCase {
    private func detect(_ text: String, caret: Int? = nil) -> ComposerTrigger? {
        let string = text as NSString
        return ComposerTriggerParser.detect(in: string, selection: NSRange(location: caret ?? string.length, length: 0))
    }

    func testSlashOpensOnlyAtTheStartOfTheMessage() {
        XCTAssertEqual(detect("/"), ComposerTrigger(kind: .slash, location: 0, query: ""))
        XCTAssertEqual(detect("/bt"), ComposerTrigger(kind: .slash, location: 0, query: "bt"))
        XCTAssertEqual(detect("  /re")?.query, "re", "after leading whitespace")
        XCTAssertEqual(detect("\n/re")?.location, 1, "after an empty first line")
        XCTAssertNil(detect("hello /btw"), "not in the middle of a message")
        XCTAssertNil(detect("a\n/btw"), "not after text on an earlier line")
        XCTAssertNil(detect("/btw "), "closes once arguments start")
        XCTAssertNil(detect("/Users/me"), "a path is not a command")
        XCTAssertNil(detect("x/y"))
        XCTAssertEqual(detect("/btw why", caret: 3)?.query, "bt", "the query ends at the caret")
    }

    func testMentionOpensAtAWordStart() {
        XCTAssertEqual(detect("@"), ComposerTrigger(kind: .mention, location: 0, query: ""))
        XCTAssertEqual(detect("look at @src/pa"), ComposerTrigger(kind: .mention, location: 8, query: "src/pa"))
        XCTAssertEqual(detect("看看 @文件")?.query, "文件")
        XCTAssertNil(detect("mail@example.com"), "not inside a word")
        XCTAssertNil(detect("@src/a.rs done"), "closed after a space")
        XCTAssertEqual(detect("@src/a.rs done", caret: 4)?.query, "src")
        XCTAssertEqual(detect("@ab")?.range, NSRange(location: 0, length: 3))
        XCTAssertNil(ComposerTriggerParser.detect(in: "@abc", selection: NSRange(location: 1, length: 2)), "a selection opens nothing")
    }

    func testTrackerHoldsStillWhileComposingAndHonoursEsc() {
        var tracker = ComposerTriggerTracker()
        XCTAssertEqual(tracker.update(text: "@sr", selection: NSRange(location: 3, length: 0), isComposing: false)?.query, "sr")
        // Pinyin being composed after the trigger is not a query yet.
        XCTAssertEqual(tracker.update(text: "@srwen'jian", selection: NSRange(location: 11, length: 0), isComposing: true)?.query, "sr")
        XCTAssertEqual(tracker.update(text: "@sr文件", selection: NSRange(location: 5, length: 0), isComposing: false)?.query, "sr文件")

        tracker.dismiss()
        XCTAssertNil(tracker.current)
        XCTAssertNil(tracker.update(text: "@sr文件x", selection: NSRange(location: 6, length: 0), isComposing: false),
                     "a dismissed trigger stays closed while it lasts")
        XCTAssertNil(tracker.update(text: "", selection: NSRange(location: 0, length: 0), isComposing: false))
        XCTAssertNotNil(tracker.update(text: "@", selection: NSRange(location: 1, length: 0), isComposing: false), "a new trigger opens again")
    }
}

/// Slash commands: parsing, the built-ins, ranking and the menu rows.
final class ComposerCommandTests: XCTestCase {
    func testParsesCommandLines() {
        XCTAssertEqual(ComposerCommandLine.parse("/btw why?"), ComposerCommandLine(name: "btw", arguments: "why?"))
        XCTAssertEqual(ComposerCommandLine.parse("  /fork"), ComposerCommandLine(name: "fork", arguments: ""))
        XCTAssertEqual(ComposerCommandLine.parse("/subtask write the tests\nthen run them "),
                       ComposerCommandLine(name: "subtask", arguments: "write the tests\nthen run them"))
        XCTAssertEqual(ComposerCommandLine.parse("/git:log --oneline")?.name, "git:log")
        XCTAssertNil(ComposerCommandLine.parse("/Users/me/file.txt is broken"))
        XCTAssertNil(ComposerCommandLine.parse("/ hello"))
        XCTAssertNil(ComposerCommandLine.parse("hi /btw"))
        XCTAssertEqual(ComposerBuiltin(rawValue: "btw"), .btw)
        XCTAssertTrue(ComposerBuiltin.btw.takesArguments)
        XCTAssertFalse(ComposerBuiltin.fork.takesArguments)
        XCTAssertEqual(ComposerBuiltin.allCases.count, 16)
    }

    func testFuzzyRanking() {
        XCTAssertNotNil(ComposerFuzzy.score("", "anything"))
        XCTAssertNil(ComposerFuzzy.score("xyz", "compact"))
        XCTAssertGreaterThan(ComposerFuzzy.score("co", "copy")!, ComposerFuzzy.score("co", "compact")!, "shorter prefix matches first")
        XCTAssertGreaterThan(ComposerFuzzy.score("com", "compact")!, ComposerFuzzy.score("com", "recommit")!, "prefix before substring")
        XCTAssertGreaterThan(ComposerFuzzy.score("log", "git:log")!, ComposerFuzzy.score("log", "blogger")!, "word start before inside")
        XCTAssertGreaterThan(ComposerFuzzy.score("rnm", "rename")!, 0, "letters in order")
        let names = ComposerBuiltin.allCases.map(\.name)
        XCTAssertEqual(ComposerFuzzy.rank(names, query: "co") { [$0] }.prefix(2), ["copy", "compact"])
        XCTAssertEqual(ComposerFuzzy.rank(names, query: "") { [$0] }, names, "no query keeps the order")
        XCTAssertEqual(ComposerFuzzy.rank(names, query: "ta") { [$0] }.first, "tasks")
    }

    func testSlashMenuRowsBuiltInsThenCustom() {
        let custom = [LocalCustomCommand(name: "review", description: "Review the diff", argumentHint: "[path]", source: .project),
                      LocalCustomCommand(name: "notes", description: "Release notes", source: .user),
                      LocalCustomCommand(name: "fork", description: "shadowed", source: .project)]
        let all = ComposerSessionState.slashItems(query: "", builtins: ComposerBuiltin.allCases, custom: custom)
        XCTAssertEqual(all.count, 18, "16 built-ins and two custom commands; a custom `fork` is shadowed")
        XCTAssertEqual(all.last?.title, "/notes", "user commands after project ones")
        XCTAssertEqual(all[16].hint, "[path]")
        let filtered = ComposerSessionState.slashItems(query: "re", builtins: ComposerBuiltin.allCases, custom: custom)
        XCTAssertEqual(filtered.first?.title, "/rename")
        XCTAssertTrue(filtered.contains { $0.title == "/review" })
        let withoutSide = ComposerSessionState.slashItems(query: "bt", builtins: ComposerBuiltin.allCases.filter { $0 != .btw }, custom: [])
        XCTAssertFalse(withoutSide.contains { $0.title == "/btw" }, "hidden when the daemon cannot answer side questions")
    }

    func testMenuMovesAndKeepsTheSelection() {
        func item(_ id: String, enabled: Bool = true) -> ComposerMenuItem {
            ComposerMenuItem(id: id, section: "s", title: id, systemImage: "doc", isEnabled: enabled, action: .effort(.low))
        }
        var menu = ComposerMenu(mode: .mention, items: [item("a"), item("b", enabled: false), item("c")])
        menu.move(1)
        XCTAssertEqual(menu.selectedItem?.id, "c", "skips disabled rows")
        menu.move(1)
        XCTAssertEqual(menu.selectedItem?.id, "a", "wraps")
        menu.move(-1)
        XCTAssertEqual(menu.selectedItem?.id, "c")
        menu.replaceItems([item("x"), item("c")])
        XCTAssertEqual(menu.selectedItem?.id, "c", "results arriving keep the highlighted row")
        menu.replaceItems([item("y")])
        XCTAssertEqual(menu.selection, 0)
    }

    func testMentionMenuRows() {
        func session(_ id: String, folder: String, sideOf: String? = nil) -> LocalSessionInfo {
            LocalSessionInfo(id: id, title: "T \(id)", cwd: folder, state: .idle, model: "m", color: 0, lastSeq: 0, createdAt: 0, updatedAt: 0,
                             sideOf: sideOf)
        }
        let current = session("me", folder: "/a")
        let rows = ComposerSessionState.sessionItems(query: "", sessions: [session("x", folder: "/b"), current, session("y", folder: "/a"),
                                                                            session("z", folder: "/a", sideOf: "me")], current: current)
        XCTAssertEqual(rows.map(\.id), ["session:y", "session:x"], "this folder first; not itself, not side sessions")
        let files = ComposerSessionState.fileItems([LocalFileHit(path: "src/", kind: .dir), LocalFileHit(path: "src/a.rs", kind: .file)])
        XCTAssertEqual(files.map(\.title), ["src/", "a.rs"])
        XCTAssertEqual(files.map(\.detail), [nil, "src/"])
        let earlier = [LocalFileHit(path: "src/parser.rs", kind: .file), LocalFileHit(path: "src/lib/", kind: .dir), LocalFileHit(path: "README.md", kind: .file)]
        XCTAssertEqual(ComposerSessionState.carriedOver(earlier, query: "pars").map(\.path), ["src/parser.rs"], "never a row the new query does not match")
        XCTAssertEqual(ComposerSessionState.carriedOver(earlier, query: "src/").map(\.path), ["src/parser.rs", "src/lib/"])
        XCTAssertEqual(ComposerSessionState.carriedOver(earlier, query: "").map(\.path), ["README.md"], "only the top level")
    }

    func testPromptHistory() {
        var history = ComposerHistory()
        let entries = ["first", "second"]
        XCTAssertNil(history.next(in: entries), "Down does nothing until browsing")
        XCTAssertEqual(history.previous(in: entries, current: "draft"), "second")
        XCTAssertEqual(history.previous(in: entries, current: "second"), "first")
        XCTAssertNil(history.previous(in: entries, current: "first"), "stops at the oldest")
        XCTAssertEqual(history.next(in: entries), "second")
        XCTAssertEqual(history.next(in: entries), "draft", "the draft comes back after the newest")
        XCTAssertFalse(history.isBrowsing)
        XCTAssertNil(history.previous(in: [], current: ""))
        XCTAssertEqual(ComposerHistory.entries(transcript: ["a", "b", "b"], sent: ["b", "c"]), ["a", "b", "c"],
                       "messages not echoed yet come last; repeats collapse")
    }

    func testMarkdownExport() {
        let items = [
            LocalTranscriptItem(seq: 1, at: 0, agentPath: ["main"], kind: .message(source: .user, text: "Fix it"),
                                extras: LocalMessageExtras(attachments: [LocalAttachment(path: "/tmp/a b.png", name: "a b.png", kind: .image)])),
            LocalTranscriptItem(seq: 2, at: 0, agentPath: ["main"], kind: .assistant(turnId: "t", text: "Done.")),
            LocalTranscriptItem(seq: 3, at: 0, agentPath: ["main", "x#1"], kind: .assistant(turnId: "t", text: "subagent")),
        ]
        let markdown = ComposerTranscriptExport.markdown(title: "Session", items: items)
        XCTAssertTrue(markdown.hasPrefix("# Session\n"))
        XCTAssertTrue(markdown.contains("Fix it"))
        XCTAssertTrue(markdown.contains("[a b.png](file:///tmp/a%20b.png)"))
        XCTAssertTrue(markdown.contains("Done."))
        XCTAssertFalse(markdown.contains("subagent"), "subagent chatter stays out")
    }
}

/// Mention chips in the text, and attachments.
/// The menu's rows take the highlight only from a pointer that moves.
final class ComposerHoverGateTests: XCTestCase {
    func testARestingPointerNeverSelects() {
        var gate = ComposerHoverGate()
        // The menu opens under the pointer: no selection.
        XCTAssertFalse(gate.pointerMoved(to: CGPoint(x: 120, y: 300)))
        // Typing narrows the list; another row now lies under the same point.
        XCTAssertFalse(gate.pointerMoved(to: CGPoint(x: 120, y: 300)))
        XCTAssertFalse(gate.pointerMoved(to: CGPoint(x: 120, y: 300)))
        // The user moves the mouse.
        XCTAssertTrue(gate.pointerMoved(to: CGPoint(x: 121, y: 300)))
        XCTAssertTrue(gate.pointerMoved(to: CGPoint(x: 121, y: 330)))
        XCTAssertFalse(gate.pointerMoved(to: CGPoint(x: 121, y: 330)))
    }
}

@MainActor
final class ComposerTextTests: XCTestCase {
    private let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14)]

    func testMentionChipsExportAndDeleteAsAUnit() {
        let text = NSMutableAttributedString(string: "see ", attributes: attributes)
        text.append(ComposerTextExport.chip(.file(path: "src/parser.rs"), display: "parser.rs", attributes: attributes))
        text.append(NSAttributedString(string: "and ", attributes: attributes))
        text.append(ComposerTextExport.chip(.session(sessionId: "ses_2", title: "Helper"), display: "Helper", attributes: attributes))
        text.append(ComposerTextExport.chip(.file(path: "src/parser.rs"), attributes: attributes))

        let exported = ComposerTextExport.export(text)
        XCTAssertEqual(exported.text, "see @src/parser.rs and @Helper @src/parser.rs ")
        XCTAssertEqual(exported.mentions, [.file(path: "src/parser.rs"), .session(sessionId: "ses_2", title: "Helper")], "each mention once")

        // A chip is one character: deleting it removes the whole mention.
        let chipLocation = 4
        XCTAssertTrue(text.attribute(.attachment, at: chipLocation, effectiveRange: nil) is ComposerMentionAttachment)
        text.deleteCharacters(in: NSRange(location: chipLocation, length: 1))
        let after = ComposerTextExport.export(text)
        XCTAssertEqual(after.text, "see  and @Helper @src/parser.rs ")
        XCTAssertEqual(after.mentions.count, 2)
        // Removing the last file chip drops the file mention.
        text.deleteCharacters(in: NSRange(location: text.length - 2, length: 1))
        XCTAssertEqual(ComposerTextExport.export(text).mentions, [.session(sessionId: "ses_2", title: "Helper")])
        XCTAssertEqual(ComposerMentionAttachment.defaultDisplay(.file(path: "src/lib/")), "lib/")
    }

    /// Return while an input method composes commits the composition and never sends.
    func testReturnDuringIMECompositionNeverSends() {
        final class Handler: ComposerTextViewHandler {
            var commands: [ComposerKeyCommand] = []
            func composerTextDidChange(_ textView: ComposerNSTextView, isComposing: Bool) {}
            func composerSelectionDidChange(_ textView: ComposerNSTextView, isComposing: Bool) {}
            func composerHandle(_ command: ComposerKeyCommand, in textView: ComposerNSTextView) -> Bool {
                commands.append(command)
                return true
            }
            func composerAccept(pasteboard: NSPasteboard, in textView: ComposerNSTextView, isDrop: Bool) -> Bool { false }
            func composerAcceptLongText(_ text: String, in textView: ComposerNSTextView) -> Bool { false }
            func composerDropTargeted(_ targeted: Bool) {}
            func composerHeightDidChange(_ height: CGFloat) {}
            var composerPasteboard: NSPasteboard { NSPasteboard(name: NSPasteboard.Name("composer-tests")) }
        }
        let textView = ComposerNSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 40))
        let handler = Handler()
        textView.handler = handler
        textView.setMarkedText("ni'hao", selectedRange: NSRange(location: 6, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(textView.hasMarkedText())
        textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertTrue(handler.commands.isEmpty, "Return while composing never sends")
        XCTAssertFalse(textView.hasMarkedText(), "it commits the composition")
        XCTAssertEqual(textView.string, "ni'hao", "and adds no newline")

        textView.setMarkedText("ma", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertTrue(handler.commands.isEmpty, "Esc belongs to the input method while it composes")
        textView.unmarkText()
        XCTAssertFalse(textView.hasMarkedText())
        textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(handler.commands, [.submit])
        textView.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
        XCTAssertEqual(handler.commands.last, .backtab)
    }

    func testAttachmentClassificationAndLimits() {
        XCTAssertEqual(ComposerFileKind.classify(URL(fileURLWithPath: "/a/shot.PNG")), ComposerFileKind(kind: .image, mime: "image/png"))
        XCTAssertEqual(ComposerFileKind.classify(URL(fileURLWithPath: "/a/photo.heic")).kind, .image)
        XCTAssertEqual(ComposerFileKind.classify(URL(fileURLWithPath: "/a/spec.pdf")), ComposerFileKind(kind: .pdf, mime: "application/pdf"))
        XCTAssertEqual(ComposerFileKind.classify(URL(fileURLWithPath: "/a/data.csv")).kind, .file)
        XCTAssertEqual(ComposerFileKind.classify(URL(fileURLWithPath: "/a/Makefile")).kind, .file)
        XCTAssertEqual(ComposerFileKind.classify(URL(fileURLWithPath: "/a/folder", isDirectory: true)).kind, .file)

        XCTAssertTrue(ComposerFileKind.imageIsSendableAsIs(mime: "image/jpeg", bytes: 400_000, longSide: 1600))
        XCTAssertFalse(ComposerFileKind.imageIsSendableAsIs(mime: "image/jpeg", bytes: 400_000, longSide: 4032), "too many pixels")
        XCTAssertFalse(ComposerFileKind.imageIsSendableAsIs(mime: "image/heic", bytes: 400_000, longSide: 1000), "the model does not read HEIC")
        XCTAssertFalse(ComposerFileKind.imageIsSendableAsIs(mime: "image/png", bytes: 8_000_000, longSide: 2000))

        XCTAssertEqual(ComposerAttachmentLimits.accepted(existing: 8, incoming: 5), 2)
        XCTAssertEqual(ComposerAttachmentLimits.accepted(existing: 10, incoming: 1), 0)
        XCTAssertNil(ComposerAttachmentLimits.sizeError(name: "big.csv", kind: .file, bytes: 50_000_000), "plain files are not copied")
        XCTAssertNotNil(ComposerAttachmentLimits.sizeError(name: "big.pdf", kind: .pdf, bytes: 10 * 1024 * 1024 + 1))
        XCTAssertNil(ComposerAttachmentLimits.sizeError(name: "ok.png", kind: .image, bytes: 10 * 1024 * 1024))
    }

    private func makeImage(width: Int, height: Int, alpha: Bool, noisy: Bool) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: alpha ? 0.5 : 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if noisy, let data = context.data {
            // Random pixels: a photo-like image that compresses badly as PNG.
            let bytes = data.bindMemory(to: UInt8.self, capacity: context.bytesPerRow * height)
            var seed: UInt32 = 7
            for index in 0..<(context.bytesPerRow * height) {
                seed = seed &* 1_103_515_245 &+ 12345
                bytes[index] = UInt8(truncatingIfNeeded: seed >> 16)
            }
        }
        return context.makeImage()!
    }

    private func source(_ image: CGImage, type: UTType) -> CGImageSource {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return CGImageSourceCreateWithData(data, nil)!
    }

    func testImagesAreScaledAndEncoded() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("composer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        // A large flat screenshot stays PNG, scaled to 2048 on its long side.
        let screenshot = try ComposerImageEncoder.prepare(source: source(makeImage(width: 4000, height: 1000, alpha: false, noisy: false), type: .png), into: folder)
        XCTAssertEqual(screenshot.mime, "image/png")
        XCTAssertEqual(screenshot.pixelWidth, 2048)
        XCTAssertEqual(screenshot.pixelHeight, 512)
        XCTAssertEqual(screenshot.url.pathExtension, "png")
        XCTAssertTrue(FileManager.default.fileExists(atPath: screenshot.url.path))
        let probe = try XCTUnwrap(ComposerImageEncoder.probe(screenshot.url))
        XCTAssertEqual(max(probe.width, probe.height), 2048)

        // A photo becomes JPEG.
        let photo = try ComposerImageEncoder.prepare(source: source(makeImage(width: 1200, height: 3000, alpha: false, noisy: true), type: .jpeg), into: folder)
        XCTAssertEqual(photo.mime, "image/jpeg")
        XCTAssertEqual(photo.pixelHeight, 2048)
        XCTAssertLessThanOrEqual(abs(photo.pixelWidth - 819), 1)

        // Transparency keeps PNG; small images are never scaled up.
        let icon = try ComposerImageEncoder.prepare(source: source(makeImage(width: 64, height: 32, alpha: true, noisy: false), type: .png), into: folder)
        XCTAssertEqual(icon.mime, "image/png")
        XCTAssertEqual([icon.pixelWidth, icon.pixelHeight], [64, 32])

        XCTAssertThrowsError(try ComposerImageEncoder.prepare(data: Data("not an image".utf8), into: folder))
    }
}

/// The composer over the scripted demo daemon: the same calls the app makes.
@MainActor
final class ComposerStateTests: XCTestCase {
    private func makeStore() -> LocalAgentStore {
        let daemon = DemoLocalDaemon(stepDelay: 0.01, tickInterval: nil)
        let store = LocalAgentStore.scripted { daemon.connect() }
        store.connect(launchDaemon: false)
        return store
    }

    func testDemoDaemonAnswersTheNewMethods() async throws {
        let store = makeStore()
        await eventually("not connected") { store.connection.isConnected && store.sessions.count == 5 }
        let cwd = try XCTUnwrap(store.session("ses_checkout")?.cwd)
        let top = try await store.searchFiles(cwd: cwd, query: "")
        XCTAssertEqual(top.items.first?.path, "docs/", "folders first")
        let inside = try await store.searchFiles(cwd: cwd, query: "src/lib/")
        XCTAssertEqual(inside.items.map(\.path), ["src/lib/components/", "src/lib/payments/"])
        let found = try await store.searchFiles(cwd: cwd, query: "pars")
        XCTAssertEqual(found.items.first?.path, "src/lib/payments/parser.ts")
        let commands = try await store.listCommands(cwd: cwd)
        XCTAssertEqual(commands.map(\.name), ["review", "release:notes"])
        let expanded = try await store.expandCommand(cwd: cwd, name: "review", arguments: "src/")
        XCTAssertTrue(expanded.contains("src/"))
    }

    func testBtwOpensASideChatThatTheSidebarNeverLists() async throws {
        let store = makeStore()
        await eventually("not connected") { store.connection.isConnected && store.sessions.count == 5 }
        let center = ComposerCenter.shared
        let state = ComposerSessionState(sessionId: "ses_docs", store: store, center: center)
        state.setPlainText("/btw why sqlite?")
        state.submit()
        await eventually("no side session") { !store.directory.sideSessions(of: "ses_docs").isEmpty }
        let side = try XCTUnwrap(store.directory.sideSessions(of: "ses_docs").first)
        XCTAssertEqual(side.title, "why sqlite?")
        XCTAssertEqual(side.preset, .readOnly)
        XCTAssertEqual(center.paneRequest?.pane, .sideChat)
        XCTAssertEqual(center.sideSelection["ses_docs"], side.id)
        XCTAssertFalse(store.sessions.contains { $0.id == side.id }, "side sessions are not listed")
        XCTAssertTrue(state.isEmpty, "the command left the field")
        await eventually("no answer") { store.lastAssistantText(of: side.id) == DemoLocalDaemon.sideAnswer }
    }

    func testSendsAttachmentsAndMentions() async throws {
        let store = makeStore()
        await eventually("not connected") { store.connection.isConnected && store.sessions.count == 5 }
        store.open("ses_docs")
        await eventually("history not loaded") { store.transcript(for: "ses_docs").lastSeq > 0 }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("composer-send-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let csv = folder.appendingPathComponent("data.csv")
        try "a,b\n1,2\n".write(to: csv, atomically: true, encoding: .utf8)

        let state = ComposerSessionState(sessionId: "ses_docs", store: store, center: ComposerCenter.shared)
        let text = NSMutableAttributedString(string: "check ", attributes: state.typingAttributes(font: state.font))
        text.append(ComposerTextExport.chip(.file(path: "README.md"), attributes: state.typingAttributes(font: state.font)))
        state.setText(text)
        state.addFiles([csv])
        XCTAssertEqual(state.attachments.map(\.kind), [.file])
        XCTAssertTrue(state.canSend)
        state.submit()
        await eventually("not echoed") {
            store.transcriptItems(for: "ses_docs").contains { $0.extras?.attachments.first?.name == "data.csv" }
        }
        let row = try XCTUnwrap(store.transcriptItems(for: "ses_docs").last { $0.extras != nil })
        XCTAssertEqual(row.extras?.mentions, [.file(path: "README.md")])
        XCTAssertEqual(row.extras?.attachments.first?.size, 8)
        guard case let .message(_, sent) = row.kind else { return XCTFail("expected a message") }
        XCTAssertEqual(sent, "check @README.md")
        XCTAssertTrue(state.isEmpty && state.attachments.isEmpty, "the draft is cleared")
        XCTAssertEqual(ComposerCenter.shared.sent["ses_docs"]?.last, "check @README.md")
    }

    func testAttachmentLimitIsEnforced() async throws {
        let store = makeStore()
        let state = ComposerSessionState(sessionId: "ses_docs", store: store, center: ComposerCenter.shared)
        let urls = (0..<12).map { URL(fileURLWithPath: "/tmp/file\($0).txt") }
        state.addFiles(urls)
        XCTAssertEqual(state.attachments.count, 10)
        XCTAssertEqual(state.error, ComposerAttachmentLimits.tooManyError)
        XCTAssertFalse(state.canAddAttachments)
        state.removeAttachment(state.attachments[0].id)
        XCTAssertEqual(state.attachments.count, 9)
    }

    func testCustomCommandExpandsAndUnknownSlashTextIsSent() async throws {
        let store = makeStore()
        await eventually("not connected") { store.connection.isConnected && store.sessions.count == 5 }
        store.open("ses_docs")
        await eventually("history not loaded") { store.transcript(for: "ses_docs").lastSeq > 0 }
        let center = ComposerCenter.shared
        let cwd = try XCTUnwrap(store.session("ses_docs")?.cwd)
        await center.refreshCommands(cwd: cwd, store: store)
        XCTAssertEqual(center.customCommands(cwd: cwd).count, 2)
        let state = ComposerSessionState(sessionId: "ses_docs", store: store, center: center)
        state.setPlainText("/review docs/")
        state.submit()
        await eventually("not expanded") { store.userMessages(of: "ses_docs").contains { $0.hasPrefix("Review the uncommitted changes in docs/") } }
        state.setPlainText("/nothing here")
        state.submit()
        await eventually("not sent") { store.userMessages(of: "ses_docs").contains("/nothing here") }
    }
}
#endif
