import XCTest
@testable import D1V

/// `MembershipStore.refresh()` at launch: several callers at once, and callers whose task is
/// cancelled while the request is in flight, still end with the plan loaded.
@MainActor
final class MembershipStoreTests: XCTestCase {
    /// Answers `/api/user/membership` after a short delay, counting requests.
    private final class SlowTransport: HTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var _count = 0
        var count: Int { lock.withLock { _count } }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            lock.withLock { _count += 1 }
            // Not cancellable on purpose: the store must not tie the request to its caller.
            let deadline = Date().addingTimeInterval(0.2)
            while Date() < deadline { await Task.yield() }
            let body = #"{"code":0,"msg":"ok","data":{"is_member":true,"plan":"build","source":"grant","enforced":false,"#
                + #""limits":{"max_projects":200},"usage":{"projects":3,"workspace_seconds":0},"#
                + #""can_create_project":true,"can_use_cloud_workspace":true}}"#
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private func makeStore() -> (MembershipStore, SlowTransport) {
        let transport = SlowTransport()
        let api = APIClient(baseURL: URL(string: "https://api.d1v.ai")!, transport: transport, tokenBox: TokenBox("t"))
        return (MembershipStore(api: api), transport)
    }

    func testConcurrentCallersShareOneRequest() async {
        let (store, transport) = makeStore()
        async let first: Void = store.refresh()
        async let second: Void = store.refresh()
        _ = await (first, second)
        XCTAssertEqual(store.plan, .build)
        XCTAssertEqual(transport.count, 1)
    }

    func testACancelledCallerDoesNotLoseTheResult() async {
        let (store, _) = makeStore()
        let first = Task { await store.refresh() }
        await Task.yield()
        first.cancel()
        // A second caller arriving while the first request is in flight waits for it.
        await store.refresh()
        XCTAssertEqual(store.plan, .build)
        XCTAssertFalse(store.isLoading)
    }

    func testAResultArrivingAfterResetIsDropped() async {
        let (store, _) = makeStore()
        let pending = Task { await store.refresh() }
        await Task.yield()
        store.reset()
        await pending.value
        XCTAssertNil(store.membership)
    }
}
