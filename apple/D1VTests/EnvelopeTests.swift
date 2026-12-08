import XCTest
@testable import D1V

final class EnvelopeTests: XCTestCase {
    private func data(_ json: String) -> Data { Data(json.utf8) }

    func testUnwrapsSuccessEnvelope() throws {
        let token: String = try Envelope.decode(from: data(#"{"code":0,"msg":"success","data":"abc.def"}"#))
        XCTAssertEqual(token, "abc.def")
    }

    func testRawPayloadWithoutEnvelopeIsData() throws {
        struct Usage: Decodable, Equatable { let total: Int }
        XCTAssertEqual(try Envelope.decode(Usage.self, from: data(#"{"total":7}"#)), Usage(total: 7))
        XCTAssertEqual(try Envelope.decode([Int].self, from: data("[1,2,3]")), [1, 2, 3])
    }

    func testNullDataDecodesAsEmptyOrOptional() throws {
        let body = data(#"{"code":0,"msg":"ok","data":null}"#)
        _ = try Envelope.decode(EmptyResponse.self, from: body)
        XCTAssertNil(try Envelope.decode(String?.self, from: body))
        XCTAssertThrowsError(try Envelope.decode(String.self, from: body)) { error in
            guard case APIError.decoding = error else { return XCTFail("\(error)") }
        }
    }

    func testEmptyBodyDecodesAsEmptyResponse() throws {
        _ = try Envelope.decode(EmptyResponse.self, from: Data(), status: 204)
    }

    func testBusinessErrorWithHTTP200() {
        XCTAssertThrowsError(try Envelope.decode(String.self, from: data(#"{"code":40000,"msg":"Invalid code","data":null}"#))) { error in
            XCTAssertEqual(error as? APIError, .business(code: 40000, message: "Invalid code"))
        }
    }

    func testPlanLimitCodesMapToDedicatedCases() {
        XCTAssertThrowsError(try Envelope.decode(EmptyResponse.self, from: data(#"{"code":40301,"msg":"limit","data":null}"#))) { error in
            XCTAssertEqual(error as? APIError, .projectLimitReached(message: "limit"))
            XCTAssertEqual((error as? APIError)?.isPlanLimit, true)
        }
        XCTAssertThrowsError(try Envelope.decode(EmptyResponse.self, from: data(#"{"code":40302,"msg":"hours","data":null}"#), status: 403)) { error in
            XCTAssertEqual(error as? APIError, .workspaceHoursExhausted(message: "hours"))
        }
        XCTAssertFalse(APIError.business(code: 40000, message: "").isPlanLimit)
    }

    func testUnauthorizedFromStatusAndFromCode() {
        XCTAssertThrowsError(try Envelope.decode(User.self, from: data(#"{"detail":"Not authenticated"}"#), status: 401)) { error in
            XCTAssertEqual(error as? APIError, .unauthorized(message: "Not authenticated"))
        }
        XCTAssertThrowsError(try Envelope.decode(User.self, from: data(#"{"code":401,"msg":"expired","data":null}"#))) { error in
            XCTAssertEqual((error as? APIError)?.isUnauthorized, true)
        }
    }

    func testHTTPErrorBodies() {
        XCTAssertThrowsError(try Envelope.decode(User.self, from: data("<html>Bad Gateway</html>"), status: 502)) { error in
            XCTAssertEqual(error as? APIError, .http(status: 502, message: ""))
        }
        XCTAssertThrowsError(try Envelope.decode(User.self, from: data(#"{"detail":{"code":40301,"msg":"limit"}}"#), status: 403)) { error in
            XCTAssertEqual(error as? APIError, .projectLimitReached(message: "limit"))
        }
    }

    func testMalformedSuccessBodyIsDecodingError() {
        XCTAssertThrowsError(try Envelope.decode(User.self, from: data("not json"))) { error in
            guard case APIError.decoding = error else { return XCTFail("\(error)") }
        }
    }
}
