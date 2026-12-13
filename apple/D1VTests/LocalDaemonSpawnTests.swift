#if os(macOS)
import Foundation
import XCTest
@testable import D1V

/// The daemon is started from a GCD thread, which blocks most signals. It must still stop on
/// SIGTERM, or quitting, updating and the launch agent cannot replace it.
final class LocalDaemonSpawnTests: XCTestCase {
    func testADetachedProcessStartedFromAGCDThreadStopsOnSIGTERM() throws {
        let started = expectation(description: "spawned")
        var pid: pid_t = 0
        var failure: Error?
        DispatchQueue.global().async {
            do {
                pid = try LocalDaemonLauncher.spawnDetached(.init(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"]))
            } catch { failure = error }
            started.fulfill()
        }
        wait(for: [started], timeout: 5)
        if let failure { throw failure }
        XCTAssertGreaterThan(pid, 0)
        kill(pid, SIGTERM)
        var status: Int32 = 0
        var reaped: pid_t = 0
        for _ in 0..<40 {
            reaped = waitpid(pid, &status, WNOHANG)
            if reaped == pid { break }
            usleep(50_000)
        }
        if reaped != pid { kill(pid, SIGKILL); _ = waitpid(pid, &status, 0) }
        XCTAssertEqual(reaped, pid, "the process ignored SIGTERM")
    }
}
#endif
