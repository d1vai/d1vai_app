#if os(macOS)
import CoreSpotlight
import XCTest
@testable import D1V

/// What Spotlight learns about sessions, and when items are added or removed.
final class SystemSpotlightTests: XCTestCase {
    private typealias F = SystemFixture

    func testRecordFromSession() {
        let session = F.session("s1", title: "Fix login", emoji: "🔐", cwd: "/tmp/wt", root: NSHomeDirectory() + "/code/app", branch: "fix/login")
        let record = SpotlightSessionRecord(session)
        XCTAssertEqual(record.uniqueIdentifier, "ai.d1v.session:s1")
        XCTAssertEqual(record.title, "🔐 Fix login")
        XCTAssertEqual(record.emoji, "🔐")
        XCTAssertEqual(record.folder, NSHomeDirectory() + "/code/app")
        XCTAssertEqual(record.contentDescription, "~/code/app · fix/login")
        XCTAssertEqual(record.keywords, ["D1V", "app", "fix/login", "🔐"])
        XCTAssertEqual(record.lastUsed, F.now.localDate)

        let plain = SpotlightSessionRecord(F.session("s2", cwd: "/srv/site"))
        XCTAssertEqual(plain.contentDescription, "/srv/site")
        XCTAssertEqual(plain.keywords, ["D1V", "site"])
        XCTAssertNil(plain.branch)
    }

    func testIdentifierRoundTrip() {
        XCTAssertEqual(SpotlightSessionRecord.sessionId(fromIdentifier: SpotlightSessionRecord.identifier(for: "abc")), "abc")
        XCTAssertNil(SpotlightSessionRecord.sessionId(fromIdentifier: "something-else"))
        XCTAssertNil(SpotlightSessionRecord.sessionId(fromIdentifier: "ai.d1v.session:"))
    }

    func testChangesIndexNewAndChangedAndRemoveArchived() {
        let a = F.session("a", title: "One"), b = F.session("b", title: "Two")
        var indexed: [LocalSessionID: SpotlightSessionRecord] = [:]
        var changes = SpotlightSessionRecord.changes(indexed: indexed, sessions: [a, b])
        XCTAssertEqual(changes.index.map(\.sessionId), ["a", "b"])
        XCTAssertTrue(changes.remove.isEmpty)
        for record in changes.index { indexed[record.sessionId] = record }

        var bumped = a
        bumped.updatedAt += 5_000
        changes = SpotlightSessionRecord.changes(indexed: indexed, sessions: [bumped, b])
        XCTAssertTrue(changes.index.isEmpty, "only the time moved")

        var renamed = b
        renamed.title = "Two, renamed"
        var archived = a
        archived.state = .archived
        changes = SpotlightSessionRecord.changes(indexed: indexed, sessions: [archived, renamed])
        XCTAssertEqual(changes.index.map(\.sessionId), ["b"])
        XCTAssertEqual(changes.remove, ["ai.d1v.session:a"])
    }

    @MainActor
    func testSearchableItemAndContinuation() {
        let record = SpotlightSessionRecord(F.session("s1", title: "Fix login", emoji: "🔐", branch: "main"))
        let item = SpotlightIndexer.item(record)
        XCTAssertEqual(item.uniqueIdentifier, "ai.d1v.session:s1")
        XCTAssertEqual(item.domainIdentifier, SpotlightSessionRecord.domain)
        XCTAssertEqual(item.attributeSet.title, "🔐 Fix login")
        XCTAssertEqual(item.attributeSet.keywords, record.keywords)

        let activity = NSUserActivity(activityType: CSSearchableItemActionType)
        activity.userInfo = [CSSearchableItemActivityIdentifier: "ai.d1v.session:s1"]
        XCTAssertEqual(SpotlightIndexer.sessionId(from: activity), "s1")
        XCTAssertNil(SpotlightIndexer.sessionId(from: NSUserActivity(activityType: "other")))
    }
}
#endif
