import XCTest
@testable import D1V

/// Chat history as the production server really sends it, and the paging cursor it accepts.
/// The sample is a trimmed response of `GET /api/projects/{id}/history` with made-up ids and text.
final class ChatHistoryPagingTests: XCTestCase {
    /// Integer ids, zone-less UTC timestamps with one-second resolution, several rows per second.
    /// Listed out of order on purpose; ids 99 and 100 share a second.
    private let page = """
    {"code":0,"msg":"success","data":[
      {"id":100,"project_id":"p-1","direction":"assistant","message_type":"result","message_text":null,
       "payload":{"type":"result","session_id":"s-1","success":true},"created_at":"2026-06-16T08:03:43"},
      {"id":98,"project_id":"p-1","direction":"user","message_type":"prompt","message_text":"Add a footer",
       "payload":{"prompt":"Add a footer","session_id":"s-1","turn_id":"t-1","engine":"codex","model":"m-1"},
       "created_at":"2026-06-16T08:03:41"},
      {"id":101,"project_id":"p-1","direction":"system","message_type":"git_commit","message_text":null,
       "payload":{"type":"git_commit","branch":"dev","project_id":"p-1","success":true},"created_at":"2026-06-16T08:03:44"},
      {"id":99,"project_id":"p-1","direction":"assistant","message_type":"system","message_text":null,
       "payload":{"type":"system","subtype":"init","session_id":"s-1"},"created_at":"2026-06-16T08:03:43"}
    ],"total":null}
    """

    private final class RecordingTransport: HTTPTransport, @unchecked Sendable {
        let body: String
        private(set) var urls: [URL] = []

        init(body: String) { self.body = body }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            urls.append(request.url!)
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private func queryItems(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { _, last in last })
    }

    func testRowsOfTheSameSecondAreOrderedByNumericId() async throws {
        let transport = RecordingTransport(body: page)
        let chat = ChatService(api: APIClient(baseURL: URL(string: "https://api.d1v.ai")!, transport: transport, tokenBox: TokenBox("tok")))

        let entries = try await chat.history(projectId: "p-1")

        // A text comparison would put "100" before "99".
        XCTAssertEqual(entries.map(\.id), ["98", "99", "100", "101"])
        XCTAssertEqual(entries.first?.createdAtRaw, "2026-06-16T08:03:41")
        XCTAssertEqual(entries.first?.numericId, 98)
        XCTAssertTrue(entries.allSatisfy { $0.createdAt != .distantPast })

        // The first page carries no cursor.
        let query = queryItems(try XCTUnwrap(transport.urls.first))
        XCTAssertNil(query["before_ts"])
        XCTAssertNil(query["before_id"])
        XCTAssertEqual(query["limit"], String(ChatService.historyPageSize))
        XCTAssertEqual(query["message_type"], "all")
    }

    func testCursorIsTheServerTimestampUnchangedPlusTheRowId() async throws {
        let transport = RecordingTransport(body: page)
        let chat = ChatService(api: APIClient(baseURL: URL(string: "https://api.d1v.ai")!, transport: transport, tokenBox: TokenBox("tok")))
        let entries = try await chat.history(projectId: "p-1")
        let oldest = try XCTUnwrap(entries.first)

        _ = try await chat.history(projectId: "p-1", before: oldest)

        // The server compares against a zone-less column: a "Z" or an offset makes it answer 500,
        // and without the id it would skip the other rows written in the cursor's second.
        let query = queryItems(try XCTUnwrap(transport.urls.last))
        XCTAssertEqual(query["before_ts"], "2026-06-16T08:03:41")
        XCTAssertEqual(query["before_id"], "98")
    }

    func testCursorWithoutAUsableTimestampOrId() {
        let local = ChatHistoryEntry(id: "local-1", direction: "user", createdAt: Date(timeIntervalSince1970: 1_781_000_000))
        var query = ChatService.historyQuery(before: local, limit: 10)
        // An entry created on the device has no server id; its timestamp alone still pages, and
        // it is written the way the server accepts.
        XCTAssertEqual(query["before_ts"] ?? nil, "2026-06-09T10:13:20")
        XCTAssertNil(query["before_id"] ?? nil)

        var blank = local
        blank.createdAtRaw = " "
        blank.id = "7"
        query = ChatService.historyQuery(before: blank, limit: 10)
        XCTAssertNil(query["before_ts"] ?? nil)
        XCTAssertNil(query["before_id"] ?? nil, "the server ignores before_id without before_ts")
    }

    func testOrderingFallsBackToTextForNonNumericIds() {
        let date = Date(timeIntervalSince1970: 1_781_000_000)
        let a = ChatHistoryEntry(id: "a", direction: "user", createdAt: date)
        let b = ChatHistoryEntry(id: "b", direction: "user", createdAt: date)
        let later = ChatHistoryEntry(id: "1", direction: "user", createdAt: date.addingTimeInterval(1))
        XCTAssertTrue(ChatHistoryEntry.isOrderedBefore(a, b))
        XCTAssertFalse(ChatHistoryEntry.isOrderedBefore(b, a))
        XCTAssertTrue(ChatHistoryEntry.isOrderedBefore(b, later))
    }
}
