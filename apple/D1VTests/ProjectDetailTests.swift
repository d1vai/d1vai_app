import XCTest
@testable import D1V

/// Records requests and answers each with the next canned body.
private final class DetailRecordingTransport: HTTPTransport, @unchecked Sendable {
    var bodies: [String] = []
    private(set) var requests: [URLRequest] = []

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let body = bodies.isEmpty ? #"{"code":0,"msg":"ok","data":null}"# : bodies.removeFirst()
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (Data(body.utf8), response)
    }
}

final class ProjectDetailTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try Envelope.decode(T.self, from: Data(json.utf8))
    }

    private func makeService() -> (ProjectDetailService, DetailRecordingTransport) {
        let transport = DetailRecordingTransport()
        let api = APIClient(baseURL: URL(string: "https://api.d1v.ai")!, transport: transport, tokenBox: TokenBox("tok"))
        return (ProjectDetailService(api: api), transport)
    }

    // MARK: - Deployments

    func testDeploymentListDecodesWrappedAndBareShapes() throws {
        let wrapped = try decode(ProjectDeploymentList.self, #"""
        {"code":0,"msg":"ok","data":{"deployments":[
          {"id":"d1","url":"","status":"success","environment":"production","created_at":"2026-12-01T10:00:00",
           "git_commit_sha":"abcdef1234567","git_commit_message":"Fix totals\n\nLonger text","vercel_deployment_id":"dpl_1",
           "vercel_domain":"shop.example.com","deployment_duration_seconds":"52"},
          {"id":7,"status":"BUILDING","environment":"preview"}
        ],"total":2}}
        """#).deployments
        XCTAssertEqual(wrapped.count, 2)
        XCTAssertTrue(wrapped[0].isProduction)
        XCTAssertEqual(wrapped[0].status, .success)
        XCTAssertEqual(wrapped[0].shortSha, "abcdef1")
        XCTAssertEqual(wrapped[0].commitTitle, "Fix totals")
        XCTAssertEqual(wrapped[0].primaryURL?.absoluteString, "https://shop.example.com")
        XCTAssertEqual(wrapped[0].durationSeconds, 52)
        XCTAssertTrue(wrapped[0].hasLogs)
        XCTAssertNotNil(wrapped[0].date)
        XCTAssertEqual(wrapped[1].id, "7")
        XCTAssertTrue(wrapped[1].status.isInProgress)
        XCTAssertFalse(wrapped[1].hasLogs)
        XCTAssertNil(wrapped[1].primaryURL)

        let bare = try decode(ProjectDeploymentList.self, #"[{"id":"x","status":"weird","environment":"dev"}]"#).deployments
        XCTAssertEqual(bare.first?.status, .other("weird"))
        XCTAssertFalse(bare[0].isProduction)
    }

    func testPreviewTrackerIgnoresStaleReadyUntilBuildIsSeen() {
        let start = Date(timeIntervalSince1970: 1_000)
        var tracker = PreviewDeployTracker(startedAt: start)
        let ready = DeployResponse(success: true, message: "deployment state: READY", productionUrl: "preview.example.com")

        // Right after the trigger the endpoint still reports the previous deployment.
        XCTAssertEqual(tracker.interpret(ready, now: start.addingTimeInterval(2)), .building(stage: nil))
        XCTAssertEqual(
            tracker.interpret(DeployResponse(success: false, message: "deployment state: building"), now: start.addingTimeInterval(5)),
            .building(stage: "BUILDING")
        )
        XCTAssertEqual(
            tracker.interpret(ready, now: start.addingTimeInterval(8)),
            .ready(URL(string: "https://preview.example.com"))
        )
    }

    func testPreviewTrackerFailureAndGracePeriod() {
        let start = Date(timeIntervalSince1970: 1_000)
        var tracker = PreviewDeployTracker(startedAt: start)
        let failed = DeployResponse(success: false, message: "Build failed: missing module", errorSummary: "missing module")
        XCTAssertEqual(tracker.interpret(failed, now: start.addingTimeInterval(3)), .building(stage: nil))
        XCTAssertEqual(tracker.interpret(DeployResponse(success: false, message: "no deployment found"), now: start.addingTimeInterval(6)), .building(stage: nil))
        XCTAssertEqual(tracker.interpret(failed, now: start.addingTimeInterval(25)), .failed("missing module"))

        var second = PreviewDeployTracker(startedAt: start)
        XCTAssertEqual(second.interpret(DeployResponse(success: false, message: "dev project is being prepared"), now: start), .building(stage: nil))
        XCTAssertEqual(second.interpret(DeployResponse(success: false, message: "deployment state: ERROR"), now: start.addingTimeInterval(4)), .failed("Error"))

        var ready = PreviewDeployTracker(startedAt: start)
        XCTAssertEqual(
            ready.interpret(DeployResponse(success: true, message: ""), now: start.addingTimeInterval(PreviewDeployTracker.gracePeriod)),
            .ready(nil)
        )
        var late = PreviewDeployTracker(startedAt: start)
        if case .failed = late.interpret(DeployResponse(success: false, message: "deployment state: BUILDING"), now: start.addingTimeInterval(PreviewDeployTracker.timeout)) {
        } else {
            XCTFail("A build that never finishes should time out")
        }
    }

    // MARK: - Release

    private let preflightJSON = #"""
    {"project_id":"p1","first_release":true,"mode":"isolated",
     "database":{"dev_status":"ready","prod_status":"not_created","prod_project_name":"p-prod","copies_data":false,"can_copy_development_data":true},
     "variables":[
       {"key":"STRIPE_KEY","description":"Stripe","is_sensitive":true,"source":"user","value_preview":"sk_***abc","prod_configured":true,"recommended_action":"set_prod"},
       {"key":"RESEND_KEY","description":null,"is_sensitive":true,"source":"platform","value_preview":"***","prod_configured":false,"recommended_action":"reuse_dev"},
       {"key":"SITE_URL","is_sensitive":false,"source":"user","prod_configured":false,"recommended_action":"set_prod"},
       {"key":"ODD","prod_configured":false,"recommended_action":"something_new"},
       {"key":""}
     ]}
    """#

    func testReleaseDraftDefaultsAndValidation() throws {
        let preflight = try decode(ReleasePreflight.self, preflightJSON)
        XCTAssertTrue(preflight.firstRelease)
        XCTAssertTrue(preflight.database.canCopyDevelopmentData)
        XCTAssertEqual(preflight.variables.map(\.key), ["STRIPE_KEY", "RESEND_KEY", "SITE_URL", "ODD"])
        XCTAssertTrue(preflight.variables[1].isPlatformManaged)

        var draft = ReleaseDraft(preflight: preflight)
        XCTAssertEqual(draft.actions["STRIPE_KEY"], .useProdExisting)
        XCTAssertEqual(draft.actions["RESEND_KEY"], .reuseDev)
        XCTAssertEqual(draft.actions["SITE_URL"], .setProd)
        XCTAssertEqual(draft.actions["ODD"], .omit)
        XCTAssertTrue(draft.availableActions(for: "STRIPE_KEY").contains(.useProdExisting))
        XCTAssertFalse(draft.availableActions(for: "SITE_URL").contains(.useProdExisting))

        XCTAssertTrue(draft.requiresReuseConfirmation)
        XCTAssertEqual(draft.keysMissingValue, ["SITE_URL"])
        XCTAssertFalse(draft.canSubmit)
        draft.values["SITE_URL"] = "  "
        XCTAssertFalse(draft.canSubmit)
        draft.values["SITE_URL"] = "https://shop.example.com"
        XCTAssertFalse(draft.canSubmit, "Reusing development values needs the confirmation")
        draft.confirmedReuse = true
        XCTAssertTrue(draft.canSubmit)
        draft.actions["RESEND_KEY"] = .omit
        draft.confirmedReuse = false
        XCTAssertTrue(draft.canSubmit)
    }

    func testReleaseRequestEncoding() throws {
        var draft = ReleaseDraft(preflight: try decode(ReleasePreflight.self, preflightJSON))
        draft.values["SITE_URL"] = "https://shop.example.com"
        draft.values["STRIPE_KEY"] = "ignored because the action keeps the production value"
        draft.confirmedReuse = true
        draft.copyDevelopmentData = true
        let request = draft.request(projectId: "p1", expectedDevCommitSha: " ", now: Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(request.idempotencyKey, "app-p1-1700000000000000")
        XCTAssertGreaterThanOrEqual(request.idempotencyKey.count, 8)

        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        XCTAssertEqual(json["confirm_managed_reuse"] as? Bool, true)
        XCTAssertEqual(json["copy_development_data"] as? Bool, true)
        XCTAssertNil(json["expected_dev_commit_sha"])
        let decisions = try XCTUnwrap(json["environment_decisions"] as? [[String: Any]])
        XCTAssertEqual(decisions.map { $0["key"] as? String }, ["STRIPE_KEY", "RESEND_KEY", "SITE_URL", "ODD"])
        XCTAssertEqual(decisions.map { $0["action"] as? String }, ["use_prod_existing", "reuse_dev", "set_prod", "omit"])
        XCTAssertNil(decisions[0]["value"])
        XCTAssertEqual(decisions[2]["value"] as? String, "https://shop.example.com")
    }

    func testReleaseStepsAndStates() throws {
        let running = try decode(ProductionRelease.self, #"""
        {"code":0,"msg":"ok","data":{"release_id":"r1","project_id":"p1","status":"running","phase":"merging_code",
         "first_release":false,"copy_development_data":false}}
        """#)
        XCTAssertEqual(running.id, "r1")
        XCTAssertTrue(running.isActive)
        XCTAssertEqual(running.steps, [.preflight, .validatingSchema, .mergingCode, .syncingEnvironment, .deploying, .verifying])
        XCTAssertEqual(running.state(of: .validatingSchema), .done)
        XCTAssertEqual(running.state(of: .mergingCode), .active)
        XCTAssertEqual(running.state(of: .deploying), .pending)

        let failed = ProductionRelease(id: "r2", status: "failed", phase: "validating_schema", firstRelease: true,
                                       copyDevelopmentData: true, errorCode: "schema_migration_required")
        XCTAssertEqual(failed.steps.count, 8)
        XCTAssertEqual(failed.state(of: .provisioningDatabase), .done)
        XCTAssertEqual(failed.state(of: .validatingSchema), .failed)
        XCTAssertEqual(failed.state(of: .copyingDevelopmentData), .pending)
        XCTAssertFalse(failed.isActive)

        let done = ProductionRelease(id: "r3", status: "succeeded", phase: "completed", productionUrl: "shop.example.com")
        XCTAssertTrue(done.steps.allSatisfy { done.state(of: $0) == .done })
        XCTAssertEqual(done.productionURL?.absoluteString, "https://shop.example.com")
    }

    // MARK: - Environment variables

    func testEnvVarDecodingAndMasking() throws {
        let list = try decode([ProjectEnvVar].self, #"""
        [{"id":3,"key":"API_KEY","value":"***","value_preview":"sk-***xyz","description":"k","is_sensitive":true,
          "environment":"prod","source":"platform","is_locked":true,"updated_at":"2026-12-01T00:00:00Z"},
         {"id":"4","key":"PLAIN","value":"hello","is_encrypted":false}]
        """#)
        XCTAssertTrue(list[0].isMasked)
        XCTAssertEqual(list[0].maskedText, "sk-***xyz")
        XCTAssertEqual(list[0].scope, .prod)
        XCTAssertFalse(list[0].canEdit)
        XCTAssertTrue(list[0].isPlatformManaged)
        XCTAssertEqual(list[1].id, 4)
        XCTAssertFalse(list[1].isMasked)
        XCTAssertEqual(list[1].maskedText, "hello")
        XCTAssertEqual(list[1].scope, .dev)
        XCTAssertTrue(list[1].canEdit)
    }

    func testDotEnvParsing() {
        let entries = DotEnv.parse("""
        # comment
        API_KEY=abc123
        export quoted="hello world"
          SPACED = value with spaces   # trailing comment
        SINGLE='it''s'
        URL=https://example.com/path?a=1#frag
        EMPTY=
        1BAD=nope
        no equals sign
        API_KEY=overridden
        """)
        XCTAssertEqual(entries.map(\.key), ["API_KEY", "QUOTED", "SPACED", "SINGLE", "URL", "EMPTY"])
        XCTAssertEqual(entries[0].value, "overridden")
        XCTAssertEqual(entries[1].value, "hello world")
        XCTAssertEqual(entries[2].value, "value with spaces")
        XCTAssertEqual(entries[3].value, "it''s")
        XCTAssertEqual(entries[4].value, "https://example.com/path?a=1#frag")
        XCTAssertEqual(entries[5].value, "")
        XCTAssertTrue(DotEnv.isValidKey("MY-KEY_2"))
        XCTAssertFalse(DotEnv.isValidKey("2KEY"))
        XCTAssertFalse(DotEnv.isValidKey("HAS SPACE"))
        XCTAssertFalse(DotEnv.isValidKey(""))
    }

    func testEnvRequestsCarryTheEnvironment() async throws {
        let (service, transport) = makeService()
        transport.bodies = [
            #"{"code":0,"msg":"ok","data":[]}"#,
            #"{"code":0,"msg":"ok","data":{"message":"ok","created":2,"updated":1,"skipped":3,"total":6}}"#,
        ]
        _ = try await service.envVars(projectId: "p1", scope: .dev, showValues: true)
        let result = try await service.importEnvVars(projectId: "p1", scope: .prod, content: "A=1", overwrite: true)
        XCTAssertEqual(result.created, 2)
        XCTAssertEqual(result.skipped, 3)

        let list = try XCTUnwrap(transport.requests.first?.url?.absoluteString)
        XCTAssertTrue(list.hasPrefix("https://api.d1v.ai/api/projects/p1/env-vars?"))
        XCTAssertTrue(list.contains("environment=dev"))
        XCTAssertTrue(list.contains("show_values=true"))

        let importRequest = transport.requests[1]
        XCTAssertEqual(importRequest.httpMethod, "POST")
        XCTAssertEqual(importRequest.url?.path, "/api/projects/p1/env-vars/batch-import")
        XCTAssertEqual(importRequest.url?.query, "environment=prod")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: importRequest.httpBody ?? Data()) as? [String: Any])
        XCTAssertEqual(body["env_content"] as? String, "A=1")
        XCTAssertEqual(body["overwrite"] as? Bool, true)
    }

    func testProjectUpdateAndTransferBodies() async throws {
        let (service, transport) = makeService()
        transport.bodies = [#"{"code":0,"msg":"ok","data":{"id":"p1","project_name":"New","project_description":"D","emoji":"🚀"}}"#]
        let updated = try await service.update(id: "p1", name: "New", summary: "D", emoji: "🚀")
        XCTAssertEqual(updated.name, "New")
        try await service.transfer(id: "p1", targetEmail: "a+b@example.com")

        XCTAssertEqual(transport.requests[0].httpMethod, "PUT")
        let update = try XCTUnwrap(JSONSerialization.jsonObject(with: transport.requests[0].httpBody ?? Data()) as? [String: String])
        XCTAssertEqual(update, ["project_name": "New", "project_description": "D", "emoji": "🚀"])
        XCTAssertEqual(transport.requests[1].url?.path, "/api/projects/p1/transfer")
        let transfer = try XCTUnwrap(JSONSerialization.jsonObject(with: transport.requests[1].httpBody ?? Data()) as? [String: String])
        XCTAssertEqual(transfer, ["target_email": "a+b@example.com"])
    }

    func testWorkspaceLimitSurfacesFromPreviewDeploy() async {
        let (service, transport) = makeService()
        transport.bodies = [#"{"code":40302,"msg":"Cloud workspace hours used up","data":null}"#]
        do {
            _ = try await service.deployPreview(projectId: "p1")
            XCTFail("Expected the plan limit error")
        } catch {
            XCTAssertTrue(error.asAPIError.isPlanLimit)
            XCTAssertEqual(error.asAPIError.businessCode, APIError.workspaceHoursCode)
        }
    }

    // MARK: - Domains

    func testDomainNames() throws {
        XCTAssertEqual(DomainName.normalize(" HTTPS://Shop.Example.com/path "), "shop.example.com")
        XCTAssertTrue(DomainName.isValid("shop.example.com"))
        XCTAssertTrue(DomainName.isValid("https://a-b.example.co.uk/"))
        XCTAssertFalse(DomainName.isValid("localhost"))
        XCTAssertFalse(DomainName.isValid("bad_domain.com"))
        XCTAssertFalse(DomainName.isValid("-bad.example.com"))
        XCTAssertFalse(DomainName.isValid("double..dot.com"))

        let list = try decode(ProjectDomainList.self, #"""
        {"platform_domain":"p.d1v.app","domains":[{"id":"5","domain":"shop.example.com","status":"pending_dns","is_primary":false,
          "verification":[{"type":"CNAME","domain":"shop.example.com","value":"cname.host.com","purpose":"routing"},{"type":"TXT","domain":"x","value":""}]}]}
        """#)
        XCTAssertEqual(list.platformDomain, "p.d1v.app")
        XCTAssertEqual(list.domains[0].id, 5)
        XCTAssertFalse(list.domains[0].isVerified)
        XCTAssertEqual(list.domains[0].verification.count, 1)
    }

    // MARK: - Database

    private var table: DatabaseTable {
        DatabaseTable(name: "orders", columns: [
            DatabaseColumn(name: "id", dataType: "integer", isNullable: false, defaultValue: "nextval('s')", isPrimaryKey: true),
            DatabaseColumn(name: "total", dataType: "numeric", isNullable: false),
            DatabaseColumn(name: "paid", dataType: "boolean", isNullable: false, defaultValue: "false"),
            DatabaseColumn(name: "note", dataType: "text", isNullable: true),
            DatabaseColumn(name: "tags", dataType: "jsonb", isNullable: true),
            DatabaseColumn(name: "title", dataType: "character varying", isNullable: false),
        ], primaryKey: ["id"])
    }

    func testSchemaDecoding() throws {
        let schema = try decode(DatabaseSchema.self, #"""
        {"tables":[{"schema":"public","name":"orders","kind":"BASE TABLE","row_count":12,
          "columns":[{"name":"id","data_type":"integer","is_nullable":false,"default":"nextval('x')","is_primary_key":true},
                     {"name":"note","data_type":"text","is_nullable":true}],"primary_key":[]},
         {"schema":"app","name":"v_sales","kind":"VIEW","columns":["a","b"]},{"name":""}]}
        """#)
        XCTAssertEqual(schema.tables.count, 2)
        XCTAssertEqual(schema.tables[0].primaryKey, ["id"])
        XCTAssertEqual(schema.tables[0].rowCount, 12)
        XCTAssertTrue(schema.tables[0].columns[0].hasDefault)
        XCTAssertEqual(schema.tables[0].columns[0].kind, .integer)
        XCTAssertTrue(schema.tables[1].isView)
        XCTAssertEqual(schema.tables[1].id, "app.v_sales")
        XCTAssertEqual(schema.tables[1].columns.map(\.name), ["a", "b"])
    }

    func testDatabaseValueConversion() {
        XCTAssertNil(DatabaseValue.text(.null))
        XCTAssertNil(DatabaseValue.text(nil))
        XCTAssertEqual(DatabaseValue.text(.number(42)), "42")
        XCTAssertEqual(DatabaseValue.text(.number(1.5)), "1.5")
        XCTAssertEqual(DatabaseValue.text(.bool(true)), "true")
        XCTAssertEqual(DatabaseValue.text(["b": 1, "a": ["x"]]), #"{"a":["x"],"b":1}"#)

        let columns = table.columns
        XCTAssertEqual(DatabaseValue.json(from: " 12 ", column: columns[0]), .number(12))
        XCTAssertNil(DatabaseValue.json(from: "1.5", column: columns[0]))
        XCTAssertEqual(DatabaseValue.json(from: "19.99", column: columns[1]), .number(19.99))
        XCTAssertEqual(DatabaseValue.json(from: "TRUE", column: columns[2]), .bool(true))
        XCTAssertNil(DatabaseValue.json(from: "maybe", column: columns[2]))
        XCTAssertEqual(DatabaseValue.json(from: " keep spaces ", column: columns[3]), .string(" keep spaces "))
        XCTAssertEqual(DatabaseValue.json(from: #"["a","b"]"#, column: columns[4]), ["a", "b"])
        XCTAssertNil(DatabaseValue.json(from: "[broken", column: columns[4]))
    }

    func testWhereClausePrefersPrimaryKey() {
        let row = DatabaseRow(id: 0, values: ["id": 7, "total": 12, "note": nil, "tags": ["a"]])
        XCTAssertEqual(DatabaseValue.whereClause(for: row, in: table), ["id": 7])

        var keyless = table
        keyless.primaryKey = []
        XCTAssertEqual(DatabaseValue.whereClause(for: row, in: keyless), ["id": 7, "total": 12])

        let missingKey = DatabaseRow(id: 1, values: ["id": nil, "total": 3])
        XCTAssertEqual(DatabaseValue.whereClause(for: missingKey, in: table), ["total": 3])
    }

    func testRowDraftInsertAndUpdate() throws {
        let columns = table.columns
        var draft = DatabaseRowDraft(columns: columns, row: nil)
        // Required number left empty.
        XCTAssertThrowsError(try draft.insertValues(columns: columns)) { error in
            XCTAssertEqual(error as? DatabaseRowDraft.InvalidValue, .init(column: "total", dataType: "numeric"))
        }
        draft.fields["total"]?.text = "48.5"
        draft.fields["note"]?.isNull = true
        draft.fields["tags"]?.text = #"["gift"]"#
        let insert = try draft.insertValues(columns: columns)
        XCTAssertEqual(insert, ["total": .number(48.5), "note": .null, "tags": ["gift"], "title": ""])
        XCTAssertNil(insert["id"], "Columns with a default are left to the database")
        XCTAssertNil(insert["paid"])

        let row = DatabaseRow(id: 0, values: ["id": 7, "total": 12, "paid": false, "note": nil, "tags": nil, "title": "A"])
        var edit = DatabaseRowDraft(columns: columns, row: row)
        XCTAssertEqual(edit.fields["note"], .init(text: "", isNull: true))
        XCTAssertTrue(try edit.updateValues(columns: columns).isEmpty)
        edit.fields["paid"]?.text = "true"
        edit.fields["note"] = .init(text: "hi", isNull: false)
        edit.fields["title"]?.isNull = true
        XCTAssertEqual(try edit.updateValues(columns: columns), ["paid": true, "note": "hi", "title": .null])
        edit.fields["total"]?.text = "abc"
        XCTAssertThrowsError(try edit.updateValues(columns: columns))
    }

    func testRowMutationRequests() async throws {
        let (service, transport) = makeService()
        let odd = DatabaseTable(schema: "public", name: "my table", columns: [])
        try await service.deleteRow(projectId: "p1", table: odd, scope: .prod, where: ["id": 7])
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "https://api.d1v.ai/api/projects/p1/db/tables/public/my%20table/rows/delete")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
        XCTAssertEqual(body["environment"] as? String, "prod")
        XCTAssertEqual((body["where"] as? [String: Any])?["id"] as? Int, 7)
        XCTAssertNil(body["values"])
    }

    // MARK: - Analytics, payments, storage, repository

    func testAnalyticsSeriesAndRange() throws {
        let series = try decode(AnalyticsSeries.self, #"""
        {"pageviews":[{"x":"2026-12-01 00:00:00","y":10},{"x":"2026-12-02T00:00:00Z","y":"30"}],
         "sessions":[{"x":"2026-12-01 00:00:00","y":4},{"x":"2026-12-02 00:00:00","y":6}]}
        """#)
        XCTAssertEqual(series.totalPageviews, 40)
        XCTAssertEqual(series.totalSessions, 10)
        XCTAssertEqual(series.viewsPerVisit ?? 0, 4, accuracy: 0.001)
        XCTAssertNil(AnalyticsSeries().viewsPerVisit)

        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let local = try XCTUnwrap(series.pageviews[0].date(in: tokyo))
        XCTAssertEqual(local.timeIntervalSince1970, 1_796_050_800, "Zone-less values are in the requested zone")
        XCTAssertEqual(series.pageviews[1].date(in: tokyo), series.sessions[1].date(in: utc))
        XCTAssertNil(AnalyticsPoint(x: "/pricing", y: 1).date())

        let now = Date(timeIntervalSince1970: 2_000_000)
        let bounds = AnalyticsRange.week.bounds(now: now)
        XCTAssertEqual(bounds.endAt, 2_000_000_000)
        XCTAssertEqual(bounds.endAt - bounds.startAt, 7 * 86_400_000)
        XCTAssertEqual(AnalyticsRange.day.unit, "hour")
        XCTAssertEqual(AnalyticsRange.quarter.unit, "day")
        XCTAssertEqual(try decode(ActiveVisitors.self, #"{"visitors":"5"}"#).visitors, 5)
    }

    func testCountryNames() {
        XCTAssertTrue(AnalyticsView.countryName("de").hasPrefix("🇩🇪 "))
        XCTAssertEqual(AnalyticsView.countryName("Narnia"), "Narnia")
    }

    func testPayDecoding() throws {
        let product = try decode([PayProduct].self, #"""
        [{"id":"p","name":"Bouquet","description":null,"active":true,
          "prices":[{"amount":"10.00","currency":"usd","active":false},{"amount":"39.50","currency":"usd","interval":"month","active":true}]}]
        """#)[0]
        XCTAssertEqual(product.primaryPrice?.amount, 39.5)
        XCTAssertEqual(product.primaryPrice?.currency, "USD")
        XCTAssertEqual(product.primaryPrice?.interval, "month")

        let transactions = try decode([PayTransaction].self, #"""
        [{"id":"stripe_1","amount":"48.00","currency":"usd","status":"succeeded","customerEmail":"a@b.co",
          "createdAt":"2026-12-01T10:00:00.000Z","product":{"id":"p","name":"Bouquet"}},
         {"id":"t2","amount":12,"status":"failed","customer_email":"c@d.co","product_name":"Old"}]
        """#)
        XCTAssertTrue(transactions[0].isSucceeded)
        XCTAssertEqual(transactions[0].productName, "Bouquet")
        XCTAssertNotNil(transactions[0].date)
        XCTAssertEqual(transactions[1].customerEmail, "c@d.co")
        XCTAssertEqual(transactions[1].productName, "Old")
        XCTAssertFalse(transactions[1].isSucceeded)
        XCTAssertNotNil(try decode(PayRevenuePoint.self, #"{"date":"2026-12-01","revenue":"12.5"}"#).day)
    }

    func testStorageDecoding() throws {
        let status = try decode(StorageStatus.self, #"""
        {"enabled":true,"provisioned":true,"writable":false,"usage":{"storedBytes":2048,"writeOps":"3","readOps":9},
         "issues":["owner_wallet_empty"],"wallet":{},"billing":{}}
        """#)
        XCTAssertTrue(status.isReady)
        XCTAssertFalse(status.writable)
        XCTAssertEqual(status.storedBytes, 2048)
        XCTAssertEqual(status.writeOps, 3)
        XCTAssertNil(status.downloadBytes)
        XCTAssertFalse(try decode(StorageStatus.self, #"{"enabled":true,"provisioned":false}"#).isReady)

        let files = try decode(ManagedStorageFileList.self, #"""
        {"files":[{"id":"f1","name":"a.png","size":10,"mimeType":"image/png","visibility":"public","createdAt":"2026-12-01T00:00:00Z"},
                  {"id":"f2","original_name":"b.pdf","mime_type":"application/pdf"},{"name":"no id"}]}
        """#).files
        XCTAssertEqual(files.count, 2)
        XCTAssertTrue(files[0].isImage)
        XCTAssertEqual(files[1].name, "b.pdf")
        XCTAssertEqual(files[1].systemImage, "doc.richtext")
    }

    func testRepositoryDecodingAndDiffLines() throws {
        let branches = try decode([RepoBranch].self, #"[{"name":"main","commit":{"sha":"abc","url":"u"},"protected":true},"dev"]"#)
        XCTAssertEqual(branches.map(\.name), ["main", "dev"])
        XCTAssertTrue(branches[0].isProtected)
        XCTAssertEqual(branches[0].sha, "abc")

        let commit = try decode([RepoCommit].self, #"""
        [{"sha":"0123456789abcdef","message":"Title line\n\nBody text\nmore","author":{"name":"Avery","email":"a@b.co","date":"2026-12-01T10:00:00Z"},
          "committer":{"name":"x"},"url":"https://example.com","stats":null}]
        """#)[0]
        XCTAssertEqual(commit.shortSha, "0123456")
        XCTAssertEqual(commit.title, "Title line")
        XCTAssertEqual(commit.body, "Body text\nmore")
        XCTAssertNotNil(commit.date)
        XCTAssertNil(commit.additions)

        let diff = try decode(CommitDiff.self, #"""
        {"sha":"abc","message":"m","files":[{"filename":"a.ts","status":"modified","additions":2,"deletions":1,"patch":"@@ -1 +1 @@\n-old\n+new\n same"},
          {"filename":"b.png","status":"added","additions":0,"deletions":0}]}
        """#)
        XCTAssertEqual(diff.additions, 2)
        XCTAssertEqual(diff.deletions, 1)
        XCTAssertNil(diff.files[1].patch)
        XCTAssertEqual(DiffLine.parse(diff.files[0].patch ?? "").map(\.kind), [.hunk, .deletion, .addition, .context])
    }

    // MARK: - Loader

    @MainActor
    func testLoaderJoinsKeysAndKeepsDataOnFailedRefresh() async {
        let loader = Loader<Int>()
        var calls = 0
        await loader.load { calls += 1; return 1 }
        await loader.load { calls += 1; return 2 }
        XCTAssertEqual(loader.value, 1, "A second load without force reuses the value")
        XCTAssertEqual(calls, 1)

        await loader.load(force: true) { throw APIError.http(status: 500, message: "boom") }
        XCTAssertEqual(loader.value, 1, "A failed refresh keeps what is shown")

        await loader.load(key: "other") { calls += 1; return 3 }
        XCTAssertEqual(loader.value, 3, "A new key reloads")
        await loader.load(key: "other") { calls += 1; return 4 }
        XCTAssertEqual(loader.value, 3)
        XCTAssertEqual(calls, 2)

        let failing = Loader<Int>()
        await failing.load { throw APIError.http(status: 500, message: "boom") }
        XCTAssertEqual(failing.state.error, .http(status: 500, message: "boom"))
        XCTAssertFalse(failing.isRefreshing)
    }

    @MainActor
    func testLoaderSurvivesCancelledCaller() async {
        let loader = Loader<String>()
        let caller = Task { @MainActor in
            await loader.load {
                try await Task.sleep(for: .milliseconds(80))
                return "done"
            }
        }
        try? await Task.sleep(for: .milliseconds(10))
        caller.cancel()
        // A second screen asks for the same value while the first load is still running.
        await loader.load { "second" }
        XCTAssertEqual(loader.value, "done")
    }
}
