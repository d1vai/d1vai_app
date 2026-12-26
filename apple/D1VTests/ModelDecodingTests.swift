import XCTest
@testable import D1V

final class ModelDecodingTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try Envelope.decode(T.self, from: Data(json.utf8))
    }

    func testMembershipFreePlan() throws {
        let membership = try decode(Membership.self, #"""
        {"code":0,"msg":"success","data":{
          "is_member":false,"plan":"free","source":"free","expires_at":null,"enforced":true,
          "limits":{"max_projects":10,"workspace_seconds_per_month":10800,"workspace_profile":"basic","workspace_storage_gib":5},
          "usage":{"projects":10,"workspace_seconds":9720,"period_start":"2026-12-01T00:00:00Z","period_end":"2027-01-01T00:00:00Z"},
          "can_create_project":false,"can_use_cloud_workspace":true}}
        """#)
        XCTAssertEqual(membership.plan, .free)
        XCTAssertFalse(membership.isMember)
        XCTAssertTrue(membership.enforced)
        XCTAssertEqual(membership.limits.maxProjects, 10)
        XCTAssertNil(membership.limits.maxCloudComputers, "an older server says nothing")
        let limits = #"{"max_projects":10,"max_cloud_computers":3}"#
        XCTAssertEqual(try JSONDecoder().decode(Membership.Limits.self, from: Data(limits.utf8)).maxCloudComputers, 3)
        XCTAssertEqual(membership.workspaceHoursLimit, 3)
        XCTAssertEqual(membership.workspaceHoursUsed, 2.7, accuracy: 0.001)
        XCTAssertEqual(membership.workspaceFraction ?? 0, 0.9, accuracy: 0.001)
        XCTAssertEqual(membership.projectsFraction, 1)
        XCTAssertFalse(membership.canCreateProject)
        XCTAssertNotNil(membership.periodEndDate)
        XCTAssertEqual(UsageLevel(fraction: membership.workspaceFraction ?? 0), .warning)
        XCTAssertEqual(UsageLevel(fraction: membership.projectsFraction), .exhausted)
    }

    func testMembershipLaunchPlanHasUnlimitedHours() throws {
        let membership = try decode(Membership.self, #"""
        {"is_member":true,"plan":"launch","source":"grant","expires_at":"2027-03-01T08:30:00.123456","enforced":false,
         "limits":{"max_projects":2000,"workspace_seconds_per_month":null,"workspace_profile":"performance","workspace_storage_gib":50},
         "usage":{"projects":12,"workspace_seconds":400000,"period_start":null,"period_end":null},
         "can_create_project":true,"can_use_cloud_workspace":true}
        """#)
        XCTAssertEqual(membership.plan, .launch)
        XCTAssertEqual(membership.source, "grant")
        XCTAssertTrue(membership.hasUnlimitedWorkspaceHours)
        XCTAssertNil(membership.workspaceFraction)
        XCTAssertNil(membership.workspaceHoursLimit)
        XCTAssertNotNil(membership.expirationDate)
        XCTAssertEqual(membership.projectsFraction, 0.006, accuracy: 0.0001)
    }

    func testMembershipToleratesUnknownPlanAndMissingFields() throws {
        let membership = try decode(Membership.self, #"{"plan":"enterprise"}"#)
        XCTAssertEqual(membership.plan, .free)
        XCTAssertTrue(membership.canCreateProject)
        XCTAssertEqual(membership.projectsFraction, 0)
    }

    func testUsageLevelThresholds() {
        XCTAssertEqual(UsageLevel(fraction: 0.849), .normal)
        XCTAssertEqual(UsageLevel(fraction: 0.85), .warning)
        XCTAssertEqual(UsageLevel(fraction: 0.999), .warning)
        XCTAssertEqual(UsageLevel(fraction: 1), .exhausted)
    }

    func testProjectDecodingIsLenient() throws {
        let projects = try decode([Project].self, #"""
        {"code":0,"msg":"success","data":[
          {"id":"p_1","project_name":"Shop","project_description":"A shop","created_at":"2026-11-01T10:00:00","updated_at":"2026-12-01T10:00:00.500000",
           "user_id":"42","project_port":3000,"emoji":"🛍️","tags":["a"],"status":"active","project_database_id":17,
           "latest_preview_url":"https://preview.example.com","vercel_prod_domain":"shop.example.com","unknown_field":{"x":1}},
          {"id":7,"project_name":"Bare"}
        ]}
        """#)
        XCTAssertEqual(projects.count, 2)
        XCTAssertEqual(projects[0].userId, 42)
        XCTAssertEqual(projects[0].databaseId, "17")
        XCTAssertTrue(projects[0].hasDatabase)
        XCTAssertTrue(projects[0].isLive)
        XCTAssertEqual(projects[0].productionURL?.absoluteString, "https://shop.example.com")
        XCTAssertEqual(projects[0].preferredPreviewURL?.host, "preview.example.com")
        XCTAssertNotNil(projects[0].updatedDate)
        XCTAssertEqual(projects[1].id, "7")
        XCTAssertEqual(projects[1].status, "active")
        XCTAssertFalse(projects[1].isLive)
    }

    func testUserAndReferralCode() throws {
        let user = try decode(User.self, #"{"code":0,"msg":"ok","data":{"id":5,"slug":null,"email":"a@b.co","referral_code":"-","is_onboarded":true}}"#)
        XCTAssertEqual(user.id, 5)
        XCTAssertEqual(user.displayName, "a@b.co")
        XCTAssertFalse(user.hasReferralCode)
    }

    func testCreateProjectRequestOmitsEmptyOptionals() throws {
        let body = try JSONEncoder().encode(CreateProjectRequest(prompt: "A blog", templateRepo: "  "))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["prompt"] as? String, "A blog")
        XCTAssertEqual(json["max_desc_len"] as? Int, 120)
        XCTAssertEqual(json["enable_database"] as? Bool, true)
        XCTAssertNil(json["template_repo"])
        XCTAssertNil(json["organization_id"])
    }

    func testWalletBalances() throws {
        let balances = try decode(WalletBalances.self, #"{"balance_expiring_usd":1.5,"balance_nonexpiring_usd":"2.25"}"#)
        XCTAssertEqual(balances.totalUSD, 3.75, accuracy: 0.0001)
    }
}
