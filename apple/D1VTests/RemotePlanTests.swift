import XCTest
@testable import D1V

/// The plan card of the iPhone and iPad: which card is pinned, who may act, what is sent.
@MainActor
final class RemotePlanTests: XCTestCase {
    private func session(preset: LocalPermissionPreset = .ask, state: LocalSessionState = .idle, plan: Bool = true) -> LocalSessionInfo {
        var session = LocalSessionInfo(id: "s", title: "s", cwd: "/", state: state, preset: preset, model: "m", color: 0,
                                       lastSeq: 1, createdAt: 0, updatedAt: 0)
        session.plan = plan
        return session
    }

    private let planRow = LocalTranscriptItem(seq: 1, at: 0, agentPath: ["main"],
                                              kind: .assistant(turnId: "t", text: "<proposed_plan>\na\n</proposed_plan>"))

    private func model(_ session: LocalSessionInfo, access: RemoteAccess = .control, running: Bool = false) -> RemotePlanActionsModel? {
        RemotePlanActionsModel(session: session, items: [planRow], running: running,
                               sendReason: access.reason(for: .send, in: session),
                               settingsReason: access.reason(for: .changeSettings, in: session))
    }

    func testActionsOnlyForTheOpenPlanOfARestingSession() {
        XCTAssertNotNil(model(session()))
        XCTAssertNil(model(session(plan: false)))
        XCTAssertNil(model(session(state: .running)))
        XCTAssertNil(model(session(), running: true))
        let ask = LocalTranscriptItem(seq: 2, at: 0, agentPath: ["main"], kind: .message(source: .user, text: "shorter"))
        XCTAssertNil(RemotePlanActionsModel(session: session(), items: [planRow, ask], running: false,
                                            sendReason: nil, settingsReason: nil))
    }

    func testAccessRulesAndTheModeAfterwards() {
        XCTAssertNil(model(session())?.disabledReason)
        XCTAssertEqual(model(session(), access: .view)?.disabledReason, RemoteAccess.view.reason(for: .send))
        let bypass = session(preset: .fullAccess)
        XCTAssertNotNil(model(bypass)?.disabledReason)
        XCTAssertNil(model(bypass, access: .full)?.disabledReason)
        XCTAssertEqual(model(session(preset: .readOnly))?.mode, .ask)
        XCTAssertEqual(model(session(preset: .acceptEdits))?.mode, .acceptEdits)
    }

    func testApprovalBeforePlanBeforeQuestion() throws {
        let approval = RemoteApprovalCardModel(
            pending: [LocalApprovalEntry(turnId: "t", approval: LocalApproval(id: "a", callId: "c", tool: "shell",
                                                                              summary: "Run", subject: "ls"))],
            approveReason: nil, mayAlwaysAllow: false)
        let plan = try XCTUnwrap(model(session()))
        let question = try XCTUnwrap(RemoteQuestion(LocalWrapUp(recap: "r", ask: "Go on?", actions: ["Yes"]), state: .idle))
        XCTAssertEqual(RemotePinnedCard(approval: approval, plan: plan, question: question), approval.map(RemotePinnedCard.approval))
        XCTAssertEqual(RemotePinnedCard(approval: nil, plan: plan, question: question), .plan(plan))
        XCTAssertEqual(RemotePinnedCard(approval: nil, plan: nil, question: question), .question(question))
        XCTAssertNil(RemotePinnedCard(approval: nil, plan: nil, question: nil))
    }

    // MARK: Over the scripted daemon

    private func connected(preset: LocalPermissionPreset) async throws -> (DemoLocalDaemon, RemoteComputerSession, LocalSessionID) {
        let daemon = DemoLocalDaemon(stepDelay: 0.005, tickInterval: nil, titleDelay: 0.01)
        let computer = RemoteComputerSession(id: "h", name: "Mac", access: .control,
                                             store: LocalAgentStore.scripted { daemon.connect() })
        computer.start()
        await eventually { computer.isConnected }
        let id = DemoLocalDaemon.emailsSession
        await eventually { computer.store.session(id) != nil }
        computer.store.setPreset(preset, for: id)
        await eventually { computer.store.session(id)?.preset == preset }
        try await computer.store.setPlanning(true, for: id)
        return (daemon, computer, id)
    }

    private func sent(_ daemon: DemoLocalDaemon) -> [String] {
        daemon.receivedParams(LocalMethod.sessionsSend, as: LocalSessionsSendParams.self).map(\.text)
    }

    func testStartingAReadOnlyPlanAsksFromNowOnAndSendsOnce() async throws {
        let (daemon, computer, id) = try await connected(preset: .readOnly)
        defer { computer.close() }
        async let first: Void = computer.carryOutPlan(in: id)
        async let second: Void = computer.carryOutPlan(in: id)
        _ = await (first, second)
        XCTAssertEqual(computer.store.session(id)?.plan, false)
        XCTAssertEqual(computer.store.session(id)?.preset, .ask)
        XCTAssertEqual(sent(daemon), [String(localized: "Carry out the plan.")])
        let update = daemon.receivedParams(LocalMethod.sessionsUpdate, as: LocalSessionsUpdateParams.self).last
        XCTAssertEqual(update?.plan, false)
        XCTAssertEqual(update?.preset, .ask)
    }

    func testNothingIsSentWhenTheUpdateFails() async throws {
        let (daemon, computer, id) = try await connected(preset: .ask)
        defer { computer.close() }
        daemon.refuseUpdates("busy")
        await computer.carryOutPlan(in: id)
        XCTAssertEqual(sent(daemon), [])
        XCTAssertEqual(computer.store.lastError, "busy")
        XCTAssertEqual(computer.store.session(id)?.plan, true)
        XCTAssertTrue(computer.startingPlans.isEmpty)
    }

    func testTurningPlanningOffSendsNothing() async throws {
        let (daemon, computer, id) = try await connected(preset: .ask)
        defer { computer.close() }
        await computer.endPlanning(in: id)
        XCTAssertEqual(computer.store.session(id)?.plan, false)
        XCTAssertEqual(sent(daemon), [])
    }
}
