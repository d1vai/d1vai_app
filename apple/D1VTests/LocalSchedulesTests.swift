#if os(macOS)
import XCTest
@testable import D1V

final class LocalSchedulesTests: XCTestCase {
    func testSpokenTimesBecomeADraft() {
        func draft(_ text: String) -> VoiceScheduleCommand? { VoiceScheduleCommand.match(text, names: []) }
        XCTAssertEqual(draft("每天早上九点帮我看一下昨晚的报错。"),
                       .draft(rule: .daily(hour: 9, minute: 0, weekdays: []), prompt: "帮我看一下昨晚的报错"))
        XCTAssertEqual(draft("帮我每周五下午三点半整理本周提交"),
                       .draft(rule: .daily(hour: 15, minute: 30, weekdays: [5]), prompt: "整理本周提交"))
        XCTAssertEqual(draft("工作日 18:05 跑一遍测试"),
                       .draft(rule: .daily(hour: 18, minute: 5, weekdays: [1, 2, 3, 4, 5]), prompt: "跑一遍测试"))
        XCTAssertEqual(draft("每隔半小时检查一下服务"), .draft(rule: .every(minutes: 30), prompt: "检查一下服务"))
        XCTAssertEqual(draft("every day at 9 pm check the logs"),
                       .draft(rule: .daily(hour: 21, minute: 0, weekdays: []), prompt: "check the logs"))
        // No time, nothing to do, or too often: not a scheduled task.
        XCTAssertNil(draft("打开微信"))
        XCTAssertNil(draft("每天九点"))
        XCTAssertNil(draft("每隔一分钟刷新页面"))
    }

    func testATaskIsRunOnlyByItsWholeName() {
        let names = [(id: "sch_1", name: "检查报错")]
        XCTAssertEqual(VoiceScheduleCommand.match("运行一下检查报错任务", names: names), .run(id: "sch_1", name: "检查报错"))
        XCTAssertNil(VoiceScheduleCommand.match("运行测试", names: names))
    }

    func testTheDaemonShapesRoundTrip() throws {
        let line = """
        {"schedules":[{"id":"sch_1","name":"n","prompt":"p","rule":{"kind":"daily","hour":9,"minute":0},
        "cwd":"/tmp","preset":"accept_edits","engine":"native","enabled":true,"created_at":1,"next_run_at":2,
        "runs":[{"started_at":1,"status":"succeeded","session_id":"ses_1","denied":1}]}]}
        """
        let list = try JSONDecoder().decode(LocalSchedulesList.self, from: Data(line.utf8))
        XCTAssertEqual(list.schedules[0].rule, .daily(hour: 9, minute: 0, weekdays: []))
        XCTAssertEqual(list.schedules[0].runs[0].denied, 1)
        let sent = try JSONSerialization.jsonObject(with: JSONEncoder().encode(list.schedules[0].spec)) as? [String: Any]
        XCTAssertEqual(sent?["preset"] as? String, "accept_edits")
        XCTAssertEqual((sent?["rule"] as? [String: Any])?["kind"] as? String, "daily")
    }
}
#endif
