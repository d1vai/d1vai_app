import XCTest
@testable import D1V

/// Records the request and answers with a canned response.
private final class StubTransport: HTTPTransport, @unchecked Sendable {
    var status = 200
    var body = #"{"code":0,"msg":"ok","data":null}"#
    private(set) var requests: [URLRequest] = []

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (Data(body.utf8), response)
    }
}

/// Answers a sign-in: a token for the code, then the user.
private final class BrowserSignInTransport: HTTPTransport, @unchecked Sendable {
    private(set) var bodies: [[String: Any]] = []

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var data = #"{"id":1,"picture":"","referral_code":"X"}"#
        if request.url?.path == "/api/auth/app/exchange" {
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data())
            bodies.append(body as? [String: Any] ?? [:])
            data = #""token""#
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (Data(#"{"code":0,"msg":"ok","data":\#(data)}"#.utf8), response)
    }
}

final class APIClientTests: XCTestCase {
    private func makeClient(base: String = "https://api.d1v.ai", token: String? = "tok") -> (APIClient, StubTransport) {
        let transport = StubTransport()
        return (APIClient(baseURL: URL(string: base)!, transport: transport, tokenBox: TokenBox(token)), transport)
    }

    func testHeadersForD1VHost() async throws {
        let (client, transport) = makeClient(token: "Bearer tok ")
        try await client.send(.get, "/api/user/info")
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Origin"), "https://www.d1v.ai")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Referer"), "https://www.d1v.ai/")
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "d1vai_app")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-D1V-Client"), "d1vai_app")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
        XCTAssertNotNil(request.value(forHTTPHeaderField: "X-D1V-Locale"))
    }

    func testNoOriginForOtherHostsAndNoAuthWithoutToken() async throws {
        let (client, transport) = makeClient(base: "http://localhost:8000", token: nil)
        try await client.send(.get, "/api/projects")
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertNil(request.value(forHTTPHeaderField: "Origin"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
    }

    func testURLBuilding() throws {
        let (client, _) = makeClient(base: "https://example.com/api/")
        XCTAssertEqual(try client.url(for: "/api/projects").absoluteString, "https://example.com/api/projects")
        let url = try client.url(for: "/api/user/verify-code", query: ["email": "a+b@c.co", "locale": "zh-Hans", "skip": nil])
        XCTAssertEqual(url.absoluteString, "https://example.com/api/user/verify-code?email=a%2Bb@c.co&locale=zh-Hans")
    }

    func testOAuthStartURL() throws {
        let (client, _) = makeClient()
        let url = try AuthService(api: client).oauthStartURL(provider: .github)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(url.path, "/api/oauth/github/start")
        XCTAssertEqual(items.first { $0.name == "redirectTo" }?.value, "d1vai://login")
        XCTAssertNotNil(items.first { $0.name == "client_language" })
    }

    func testUnauthorizedHandlerFiresOnlyForAuthenticatedPrivateEndpoints() async {
        let (client, transport) = makeClient()
        let fired = expectation(description: "unauthorized")
        fired.assertForOverFulfill = true
        client.setUnauthorizedHandler { fired.fulfill() }
        transport.status = 401
        transport.body = #"{"detail":"Not authenticated"}"#

        // Wrong password on a public endpoint must not end the session.
        do {
            let _: String = try await client.post("/api/user/login/password", body: ["email": "a@b.co"])
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? APIError)?.isUnauthorized, true)
        }
        do {
            let _: User = try await client.get("/api/user/info")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? APIError)?.isUnauthorized, true)
        }
        await fulfillment(of: [fired], timeout: 1)
    }

    func testBusinessCode401AlsoEndsSession() async {
        let (client, transport) = makeClient()
        let fired = expectation(description: "unauthorized")
        client.setUnauthorizedHandler { fired.fulfill() }
        transport.body = #"{"code":401,"msg":"Token expired","data":null}"#
        do {
            let _: [Project] = try await client.get("/api/projects")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? APIError, .unauthorized(message: "Token expired"))
        }
        await fulfillment(of: [fired], timeout: 1)
    }

    func testPostEncodesBody() async throws {
        let (client, transport) = makeClient()
        transport.body = #"{"code":0,"msg":"ok","data":{"project":{"id":"p1","project_name":"Blog"},"session":null}}"#
        let result = try await ProjectService(api: client).create(CreateProjectRequest(prompt: "A blog"))
        XCTAssertEqual(result.project.id, "p1")
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/projects/create-with-integrations")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(json["prompt"] as? String, "A blog")
    }

    /// "Continue with D1V": only the answer to the pending request is exchanged, once, with the
    /// verifier whose hash the browser saw.
    @MainActor
    func testBrowserSignInExchangesOnlyItsOwnAnswer() async throws {
        let transport = BrowserSignInTransport()
        let api = APIClient(baseURL: URL(string: "https://api.test")!, transport: transport)
        let store = AuthStore(api: api, keychain: InMemoryKeychain([:]), persistsUser: false)
        await store.restore()
        let page = store.beginBrowserSignIn()
        let query = try XCTUnwrap(URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems)
        let request = try XCTUnwrap(store.browserSignIn)
        XCTAssertEqual(query.first { $0.name == "state" }?.value, request.state)
        XCTAssertEqual(query.first { $0.name == "code_challenge" }?.value?.count, 43)
        XCTAssertFalse(page.absoluteString.contains(request.verifier))
        // RFC 7636, appendix B.
        XCTAssertEqual(BrowserSignIn(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk").challenge, "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")

        let foreign = try await store.handleLoginCallback(URL(string: "d1vai://login?provider=d1v&code=x&state=other")!)
        XCTAssertFalse(foreign)
        XCTAssertTrue(transport.bodies.isEmpty)
        let answer = URL(string: "d1vai://login?provider=d1v&code=abc&state=\(request.state)")!
        let handled = try await store.handleLoginCallback(answer)
        XCTAssertTrue(handled)
        XCTAssertTrue(store.isSignedIn)
        XCTAssertNil(store.browserSignIn)
        let again = try await store.handleLoginCallback(answer)
        XCTAssertFalse(again)
        XCTAssertEqual(transport.bodies.count, 1)
        XCTAssertEqual(transport.bodies.first?["code"] as? String, "abc")
        XCTAssertEqual(transport.bodies.first?["code_verifier"] as? String, request.verifier)
    }

    func testOAuthCallbackParsing() throws {
        XCTAssertEqual(try OAuthCallback.code(from: URL(string: "d1vai://login?code=abc123")!), "abc123")
        XCTAssertTrue(OAuthCallback.isLoginCallback(URL(string: "d1vai:///login?code=x")!))
        XCTAssertFalse(OAuthCallback.isLoginCallback(URL(string: "d1vai://projects")!))
        XCTAssertFalse(OAuthCallback.isLoginCallback(URL(string: "https://login?code=x")!))
        XCTAssertThrowsError(try OAuthCallback.code(from: URL(string: "d1vai://login?oauth_error=access_denied")!)) { error in
            XCTAssertEqual(error as? APIError, .business(code: -1, message: "access_denied"))
        }
        XCTAssertThrowsError(try OAuthCallback.code(from: URL(string: "d1vai://login")!))
    }

    func testMultipartEncoding() {
        let form = MultipartForm(fields: ["kind": "avatar"], files: [.init(filename: "a.png", contentType: "image/png", data: Data([1, 2, 3]))], boundary: "B")
        let text = String(decoding: form.encoded(), as: UTF8.self)
        XCTAssertEqual(form.contentType, "multipart/form-data; boundary=B")
        XCTAssertTrue(text.hasPrefix("--B\r\nContent-Disposition: form-data; name=\"kind\"\r\n\r\navatar\r\n"))
        XCTAssertTrue(text.contains("name=\"file\"; filename=\"a.png\"\r\nContent-Type: image/png\r\n\r\n"))
        XCTAssertTrue(text.hasSuffix("\r\n--B--\r\n"))
    }

    /// Saving with `publish: false` leaves a public post public on the server, so the app takes it down itself.
    func testSharingWithVisibleOffTakesAPublicPostDown() async throws {
        let (client, transport) = makeClient()
        let community = CommunityService(api: client)
        func paths() -> [String] { transport.requests.compactMap { $0.url?.path } }

        transport.body = #"{"code":0,"msg":"ok","data":{"id":7,"slug":"a","status":"published"}}"#
        try await community.upsertPost(projectId: "p", title: "T", summary: "S", publish: false)
        XCTAssertEqual(paths(), ["/api/community/posts", "/api/community/posts/7/unpublish"])

        try await community.upsertPost(projectId: "p", title: "T", summary: "S", publish: true)
        XCTAssertEqual(paths().count, 3, "a post that stays public needs no second call")

        transport.body = #"{"code":0,"msg":"ok","data":{"id":7,"slug":"a","status":"draft"}}"#
        try await community.upsertPost(projectId: "p", title: "T", summary: "S", publish: false)
        XCTAssertEqual(paths().count, 4, "a draft is already hidden")
    }

    #if DEBUG
    func testDemoSharedProjectCanBeHiddenAndShownAgain() async throws {
        let server = DemoServer()
        server.latency = .zero
        DemoCommunityFixtures.install(on: server)
        let community = CommunityService(api: APIClient(baseURL: APIClient.defaultBaseURL, transport: server))
        for visible in [true, false, true] {
            try await community.upsertPost(projectId: "share-test", title: "Title", summary: "Summary", publish: visible)
            let post = try await community.post(forProject: "share-test")
            XCTAssertEqual(post?.isPublished, visible)
        }
    }

    func testDemoServerAnswersCoreRoutesAndEnforcesLimit() async throws {
        let server = DemoServer()
        server.latency = .zero
        DemoData.install(on: server)
        let client = APIClient(baseURL: APIClient.defaultBaseURL, transport: server)
        let projects = ProjectService(api: client)

        let initial = try await projects.list()
        XCTAssertEqual(initial.count, DemoData.projects.count)
        let templates = try await projects.templates()
        XCTAssertFalse(templates.isEmpty)
        let one = try await projects.project(id: "demo-2")
        XCTAssertEqual(one.name, "Trailhead")

        try await projects.delete(id: "demo-2")
        let afterDelete = try await projects.list()
        XCTAssertEqual(afterDelete.count, initial.count - 1)

        let membership = try await UserService(api: client).membership()
        XCTAssertEqual(membership.usage.projects, afterDelete.count)

        for _ in afterDelete.count..<membership.limits.maxProjects {
            _ = try await projects.create(CreateProjectRequest(prompt: "another demo project"))
        }
        do {
            _ = try await projects.create(CreateProjectRequest(prompt: "one too many"))
            XCTFail("expected the project limit")
        } catch {
            XCTAssertEqual((error as? APIError)?.isPlanLimit, true)
        }

        do {
            let _: JSONValue = try await client.get("/api/not/registered")
            XCTFail("expected demoUnavailable")
        } catch {
            XCTAssertEqual(error as? APIError, .demoUnavailable(route: "GET /api/not/registered"))
        }
    }
    #endif
}
