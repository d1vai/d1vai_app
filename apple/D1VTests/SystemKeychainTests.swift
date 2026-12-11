#if os(macOS)
import XCTest
@testable import D1V

/// `ProviderKeyVault` against a throw-away Keychain service.
final class SystemKeychainTests: XCTestCase {
    private var vault: ProviderKeyVault!

    override func setUp() {
        vault = ProviderKeyVault(service: "ai.d1v.local.providers.tests.\(UUID().uuidString)")
    }

    override func tearDown() {
        for id in (try? vault.profileIds()) ?? [] { try? vault.delete(id) }
    }

    func testRoundTrip() throws {
        XCTAssertEqual(ProviderKeyVault().service, "ai.d1v.local.providers")
        XCTAssertNil(try vault.key(for: "openai"))
        try vault.set("sk-test-1", for: "openai")
        XCTAssertEqual(try vault.key(for: "openai"), "sk-test-1")
        try vault.set("sk-test-2", for: "openai")
        XCTAssertEqual(try vault.key(for: "openai"), "sk-test-2", "replaced, not duplicated")
        try vault.set("ant-test", for: "anthropic")
        XCTAssertEqual(try vault.profileIds(), ["anthropic", "openai"])
        try vault.delete("openai")
        XCTAssertNil(try vault.key(for: "openai"))
        XCTAssertNoThrow(try vault.delete("openai"), "deleting twice is fine")
        XCTAssertEqual(try vault.profileIds(), ["anthropic"])
    }

    func testOtherServicesAreSeparate() throws {
        try vault.set("k", for: "p")
        let other = ProviderKeyVault(service: vault.service + ".other")
        XCTAssertNil(try other.key(for: "p"))
        XCTAssertEqual(try other.profileIds(), [])
    }
}
#endif
