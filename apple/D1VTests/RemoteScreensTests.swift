import XCTest
@testable import D1V

/// What the Computers screens of the iPhone and iPad decide.
@MainActor
final class RemoteScreensTests: XCTestCase {
    private func session(_ id: String, folder: String = "/code/a", state: LocalSessionState = .idle,
                         updated: LocalMillis, lastSeq: UInt64 = 1, title: String? = nil) -> LocalSessionInfo {
        LocalSessionInfo(id: id, title: title ?? id, cwd: folder, state: state, model: "m", color: 0,
                         lastSeq: lastSeq, createdAt: 0, updatedAt: updated)
    }

    func testWaitingSessionsComeFirstThenFoldersNewestFirst() {
        let sessions = [
            session("old", folder: "/code/a", updated: 1),
            session("new", folder: "/code/b", updated: 5),
            session("waiting", folder: "/code/a", state: .waiting, updated: 2),
            session("asked", folder: "/code/b", updated: 3),
            session("mid", folder: "/code/a", updated: 4),
        ]
        let sections = RemoteSessionList.sections(sessions, pending: ["asked"])
        XCTAssertEqual(sections.map(\.id), ["", "/code/b", "/code/a"])
        XCTAssertEqual(sections.map { $0.sessions.map(\.id) }, [["asked", "waiting"], ["new"], ["mid", "old"]])
        XCTAssertTrue(sections[0].needsAnswer)
        XCTAssertEqual(sections[1].title, "b")
    }

    func testSearchMatchesEveryWordOfTitleOrFolder() {
        let sessions = [session("1", folder: "/code/shop", updated: 1, title: "Apple Pay"),
                        session("2", folder: "/code/docs", updated: 2, title: "Apple links")]
        XCTAssertEqual(RemoteSessionList.sections(sessions, search: "apple SHOP").flatMap(\.sessions).map(\.id), ["1"])
        XCTAssertEqual(RemoteSessionList.sections(sessions, search: "zzz"), [])
    }

    func testRowStatus() {
        XCTAssertEqual(RemoteSessionStatus(session("a", state: .running, updated: 0)), .running)
        XCTAssertEqual(RemoteSessionStatus(session("a", updated: 0)), .done)
        XCTAssertEqual(RemoteSessionStatus(session("a", updated: 0, lastSeq: 0)), .fresh)
        XCTAssertEqual(RemoteSessionStatus(session("a", state: .interrupted, updated: 0)), .interrupted)
        XCTAssertEqual(RemoteSessionStatus(session("a", updated: 0), hasPending: true), .waiting)
    }

    func testConnectionBar() {
        XCTAssertNil(RemoteConnectionBarModel(.connected))
        XCTAssertEqual(RemoteConnectionBarModel(.connecting)?.canRetry, false)
        XCTAssertEqual(RemoteConnectionBarModel(.computerOffline)?.canRetry, true)
        XCTAssertEqual(RemoteConnectionBarModel(.computerOffline)?.isWorking, false)
        XCTAssertEqual(RemoteConnectionBarModel(.reconnecting(nil))?.isWorking, true)
        XCTAssertEqual(RemoteConnectionBarModel(.accessRemoved)?.canRetry, false)
        XCTAssertEqual(RemoteConnectionBarModel(.computerOffline)?.message, RemoteConnectionState.computerOffline.message)
    }

    func testTheWordsOfAPausedComputer() {
        var computer = RemoteComputer(id: "h", name: "Mac", platform: "macos", isOnline: true, access: .control, publicKey: Data())
        let allowed = RemoteComputerText.detail(computer)
        computer.isPaused = true
        XCTAssertNotEqual(RemoteComputerText.detail(computer), allowed)
        XCTAssertEqual(RemoteComputerText.detail(computer), String(localized: "Paused by your plan"))
        XCTAssertEqual(RemoteConnectionBarModel(.paused)?.message, RemoteError.paused.message)
        XCTAssertEqual(RemoteConnectionBarModel(.paused)?.canRetry, true)
        XCTAssertEqual(RemoteConnectionBarModel(.paused)?.isWorking, false)

        XCTAssertNil(RemoteComputerText.coverage(nil))
        XCTAssertNil(RemoteComputerText.coverage(RemoteHostLimit(plan: "free", maxComputers: 1, enforced: false)))
        XCTAssertNil(RemoteComputerText.coverage(RemoteHostLimit(enforced: true)))
        let one = RemoteComputerText.coverage(RemoteHostLimit(maxComputers: 1, enforced: true))
        let three = RemoteComputerText.coverage(RemoteHostLimit(maxComputers: 3, enforced: true))
        XCTAssertNotEqual(one, three)
        XCTAssertTrue(three?.contains("3") == true)
    }

    func testEveryPermissionModeIsListedWithWhyItIsNotAllowed() {
        let options = RemotePermissionOption.all { $0 == .fullAccess ? "needs full" : nil }
        XCTAssertEqual(options.map(\.preset), [.readOnly, .ask, .acceptEdits, .fullAccess])
        XCTAssertEqual(options.map(\.reason), [nil, nil, nil, "needs full"])
    }

    private struct Owner: RemoteOwnerAuthenticating {
        var canAuthenticate = true
        var accepts = true
        func authenticate(reason: String) async -> Bool { accepts }
    }

    func testBypassNeedsAPasscodeAndTheOwner() async {
        let noPasscode = await RemoteBypassGate.check(Owner(canAuthenticate: false))
        let refused = await RemoteBypassGate.check(Owner(accepts: false))
        let owner = await RemoteBypassGate.check(Owner())
        XCTAssertEqual(noPasscode, .refused)
        XCTAssertEqual(refused, .cancelled)
        XCTAssertEqual(owner, .confirm)
    }

    private struct Lost: Error {}

    func testDraftsArePerSessionAndComeBackWhenSendingFails() async {
        let drafts = RemoteDrafts()
        drafts["a"] = "  hello "
        drafts["b"] = "other"
        var sent: [String] = []
        let ok = await drafts.submit("a") { sent.append($0) }
        XCTAssertNil(ok)
        XCTAssertEqual(sent, ["hello"])
        XCTAssertEqual(drafts["a"], "")
        XCTAssertEqual(drafts["b"], "other")

        drafts["a"] = "again"
        let failure = await drafts.submit("a") { _ in
            drafts["a"] = "typed meanwhile"
            throw Lost()
        }
        XCTAssertNotNil(failure)
        XCTAssertEqual(drafts["a"], "again\ntyped meanwhile")
    }

    private func entry(_ id: String, pattern: String? = "src/**", localOnly: Bool = false) -> LocalApprovalEntry {
        LocalApprovalEntry(turnId: "t", approval: LocalApproval(id: id, callId: "c", tool: "bash", summary: "Run",
                                                                subject: "ls", grantPattern: pattern, localOnly: localOnly))
    }

    func testApprovalCard() throws {
        XCTAssertNil(RemoteApprovalCardModel(pending: [], approveReason: nil, mayAlwaysAllow: true))

        let control = try XCTUnwrap(RemoteApprovalCardModel(pending: [entry("1"), entry("2")], approveReason: nil,
                                                            mayAlwaysAllow: false))
        XCTAssertEqual(control.entry.approval.id, "1")
        XCTAssertEqual(control.more, 1)
        XCTAssertTrue(control.canAnswer)
        XCTAssertFalse(control.showsAlwaysAllow)

        let full = RemoteApprovalCardModel(pending: [entry("1")], approveReason: nil, mayAlwaysAllow: true)
        XCTAssertEqual(full?.showsAlwaysAllow, true)
        XCTAssertEqual(RemoteApprovalCardModel(pending: [entry("1", pattern: nil)], approveReason: nil,
                                               mayAlwaysAllow: true)?.showsAlwaysAllow, false)

        let local = RemoteApprovalCardModel(pending: [entry("1", localOnly: true)], approveReason: nil, mayAlwaysAllow: true)
        XCTAssertEqual(local?.localOnly, true)
        XCTAssertEqual(local?.canAnswer, false)
        XCTAssertEqual(local?.showsAlwaysAllow, false)

        let viewing = RemoteApprovalCardModel(pending: [entry("1")], approveReason: "view only", mayAlwaysAllow: false)
        XCTAssertEqual(viewing?.canAnswer, false)
        XCTAssertEqual(viewing?.disabledReason, "view only")
    }

    func testQuestionOnlyWhileTheSessionIsIdle() {
        let wrapUp = LocalWrapUp(recap: "r", ask: "Go on?", actions: ["Yes"])
        XCTAssertEqual(RemoteQuestion(wrapUp, state: .idle)?.actions, ["Yes"])
        XCTAssertNil(RemoteQuestion(wrapUp, state: .running))
        XCTAssertNil(RemoteQuestion(LocalWrapUp(recap: "r"), state: .idle))
    }

    func testSlashCommands() {
        let commands = [LocalCustomCommand(name: "review"), LocalCustomCommand(name: "release:notes")]
        XCTAssertEqual(RemoteSlash.query("/re"), "re")
        XCTAssertNil(RemoteSlash.query("/review now"))
        XCTAssertNil(RemoteSlash.query("a/b"))
        XCTAssertEqual(RemoteSlash.matches(commands, query: "notes").map(\.name), ["release:notes"])
        XCTAssertEqual(RemoteSlash.call("/review the diff", commands: commands)?.arguments, "the diff")
        XCTAssertNil(RemoteSlash.call("/usr/bin is missing", commands: commands))
    }

    func testModelSearchAndChipTitle() {
        let catalog = LocalModelsListResult(providers: [
            LocalModelProvider(id: nil, name: "PAI", kind: .pai,
                               models: [LocalModelInfo(id: "kimi", supportsEffort: true, free: true)]),
            LocalModelProvider(id: "or", name: "OpenRouter", models: [LocalModelInfo(id: "gpt", name: "GPT 5")]),
        ], default: nil)
        XCTAssertEqual(RemoteModels.filtered(catalog.providers, query: "router gpt").map(\.name), ["OpenRouter"])
        XCTAssertEqual(RemoteModels.title(LocalModelChoice(provider: nil, model: "kimi", effort: .medium), in: catalog),
                       "kimi · \(LocalEffort.medium.title)")
        XCTAssertEqual(RemoteModels.title(LocalModelChoice(provider: "or", model: "gpt"), in: catalog), "GPT 5")
    }

    func testTranscriptWindowKeepsItsFirstRow() {
        var ids = Array(UInt64(100)..<200)
        var window = RemoteTranscriptWindow()
        window.pin(in: ids)
        XCTAssertEqual(window.start(in: ids), 70)
        ids.append(200)
        ids.insert(contentsOf: 1..<10, at: 0)
        XCTAssertEqual(ids[window.start(in: ids)], 170)
        window.extend(in: ids)
        XCTAssertEqual(ids[window.start(in: ids)], 140)
    }

    func testScrollingFollowsTheEndAndStaysPutOtherwise() {
        func offset(following: Bool, prepended: Bool) -> CGFloat? {
            RemoteScrollRule.offset(current: 100, following: following, prepended: prepended, oldHeight: 1000,
                                    newHeight: 1300, viewport: 600, topInset: 50, bottomInset: 0)
        }
        XCTAssertEqual(offset(following: true, prepended: false), 700)
        XCTAssertNil(offset(following: false, prepended: false), "text streaming below leaves the reader alone")
        XCTAssertEqual(offset(following: false, prepended: true), 400, "rows put in front move the offset with them")
        XCTAssertEqual(RemoteScrollRule.endOffset(contentHeight: 100, viewport: 600, topInset: 50, bottomInset: 0), -50)
    }

    func testComputerText() {
        XCTAssertEqual(RemoteComputerText.symbol(name: "Avery's MacBook Pro", platform: "macos"), "laptopcomputer")
        XCTAssertEqual(RemoteComputerText.symbol(name: "Mac mini", platform: "macos"), "macmini")
        XCTAssertEqual(RemoteComputerText.symbol(name: "Office", platform: "macos"), "desktopcomputer")
        XCTAssertEqual(RemoteComputerText.symbol(name: "Box", platform: "linux"), "pc")
    }

    #if os(macOS)
    func testComputersIsNotOnTheMac() {
        XCTAssertFalse(AppRoute.computers.isAvailable)
        XCTAssertFalse(AppRoute.tabs.contains(.computers))
        XCTAssertFalse(AppRoute.sidebar.contains(.computers))
    }
    #endif
}
