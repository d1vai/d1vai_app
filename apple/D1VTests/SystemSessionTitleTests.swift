#if os(macOS)
import XCTest
@testable import D1V

/// The `titler` provider: argument parsing, output checks and the JSON it answers with.
final class SystemSessionTitleTests: XCTestCase {
    private let emojis = ["🛒", "🐛", "❤️"]

    private func request(language: String = "en") -> SessionTitleRequest {
        SessionTitleRequest(userText: "add a checkout page", emojis: emojis, languageHint: language)
    }

    func testParsesDaemonArguments() throws {
        let arguments: JSONValue = .object([
            "user_text": .string("修复登录"),
            "assistant_text": .null,
            "emojis": .array([.string("🐛"), .string("🔐")]),
            "language_hint": .string("zh-Hans"),
        ])
        let parsed = try SessionTitleRequest(arguments: arguments)
        XCTAssertEqual(parsed, SessionTitleRequest(userText: "修复登录", assistantText: nil, emojis: ["🐛", "🔐"], languageHint: "zh-Hans"))
        XCTAssertThrowsError(try SessionTitleRequest(arguments: .object(["emojis": .array([])])))
        XCTAssertThrowsError(try SessionTitleRequest(arguments: .object(["user_text": .string("  ")])))
    }

    func testEmojiMustBeOneOfTheList() {
        XCTAssertEqual(SessionTitleRules.emoji("🐛", allowed: emojis), "🐛")
        XCTAssertEqual(SessionTitleRules.emoji(" 🐛 ", allowed: emojis), "🐛")
        XCTAssertEqual(SessionTitleRules.emoji("🚀", allowed: emojis), "🛒", "falls back to the first allowed emoji")
        XCTAssertEqual(SessionTitleRules.emoji("❤", allowed: emojis), "❤️", "variation selector tolerated")
        XCTAssertEqual(SessionTitleRules.emoji("🚀", allowed: []), SessionTitleRules.defaultEmoji)
    }

    func testTitleIsTidied() {
        XCTAssertEqual(SessionTitleRules.title("Add a checkout page."), "Add a checkout page")
        XCTAssertEqual(SessionTitleRules.title("\"Fix the login bug!\"\nBecause…"), "Fix the login bug")
        XCTAssertEqual(SessionTitleRules.title("Title: Speed up the CI build"), "Speed up the CI build")
        XCTAssertEqual(SessionTitleRules.title("One two three four five six seven eight nine ten"), "One two three four five six seven eight")
        XCTAssertEqual(SessionTitleRules.title("修复登录页面在 Safari 上的跳转问题。"), "修复登录页面在 Safari 上的跳转问题")
        XCTAssertEqual(SessionTitleRules.title("为结账页面增加优惠券输入和价格计算以及订单确认步骤"), "为结账页面增加优惠券输入和价格计")
        XCTAssertEqual(SessionTitleRules.title("Port to C#"), "Port to C#")
        XCTAssertNil(SessionTitleRules.title("  …  "))
        XCTAssertNil(SessionTitleRules.title(""))
    }

    func testResultAndOutputJSON() throws {
        let result = try SessionTitleRules.result(emoji: "🚀", title: "Add a checkout page.", request: request())
        XCTAssertEqual(result, SessionTitleResult(emoji: "🛒", title: "Add a checkout page"))
        XCTAssertEqual(try SessionTitleRules.outputJSON(result), #"{"emoji":"🛒","title":"Add a checkout page"}"#)
        XCTAssertThrowsError(try SessionTitleRules.result(emoji: "🛒", title: "!!", request: request()))
    }

    func testRegistrationAndPrompt() {
        let registration = SessionTitleRules.registration
        XCTAssertEqual(registration.provider, "titler")
        XCTAssertEqual(registration.tools.map(\.name), ["session_title"])
        XCTAssertTrue(registration.tools[0].readOnly)
        XCTAssertNotNil(registration.tools[0].parameters["properties"]?["emojis"])
        let prompt = SessionTitleRules.prompt(for: request(language: "zh-Hans"))
        XCTAssertTrue(prompt.contains("🛒 🐛 ❤️"))
        XCTAssertTrue(prompt.contains("zh-Hans"))
        XCTAssertTrue(prompt.contains("User: add a checkout page"))
    }

    func testProviderRejectsOtherTools() async {
        do {
            _ = try await SessionTitleProvider.answer(LocalProviderCall(sessionId: "s", tool: "other", arguments: .null))
            XCTFail("expected an error")
        } catch let error as LocalRPCError {
            XCTAssertEqual(error.code, .methodNotFound)
        } catch {
            XCTFail("unexpected \(error)")
        }
    }
}
#endif
