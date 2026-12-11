#if os(macOS)
import Darwin
import Foundation
import Observation
import XCTest
@testable import D1V

/// Realistic, deterministic inputs for `LocalPerformanceTests`.
enum PerfFixtures {
    /// A ~1 KiB tool output (a test run's tail).
    static let toolOutput: String = {
        var lines: [String] = []
        var index = 0
        while lines.joined(separator: "\n").utf8.count < 1024 {
            lines.append(" ✓ src/lib/payments/case\(index).test.ts (\(index % 7 + 1) tests) \(index * 3 % 97)ms")
            index += 1
        }
        return lines.joined(separator: "\n")
    }()

    static let reasoning = String(repeating: "Checkout renders a Stripe Payment Element, so the button goes next to it. ", count: 4)

    /// An assistant reply of about 1.5 KB: a heading, paragraphs with inline code, a list and a code block.
    static let assistantMarkdown = """
    ## What changed

    The checkout only uses the **card** path, so Apple Pay goes next to the `PaymentElement`. I added a \
    `PaymentRequestButton` that only shows when the browser supports it, and moved the intent creation \
    into `src/routes/api/intent/+server.ts` so both flows share it.

    1. `PayButtons.svelte` renders the new button and keeps the compact layout.
    2. `+page.server.ts` creates the payment request with the order total and currency.
    3. The tests in `src/lib/payments` cover the new request path and the *declined* case.

    ```ts
    export async function createIntent(order: Order): Promise<Intent> {
      const amount = Math.round(order.total * 100)
      const intent = await stripe.paymentIntents.create({ amount, currency: order.currency })
      return { id: intent.id, secret: intent.client_secret ?? '' }
    }
    ```

    The preview server on :3000 picked the change up; the payment tests still pass. Next I'll add the \
    domain association file so Safari shows the button on the live site, and check [the docs](https://stripe.com/docs) \
    for the remaining steps.
    """

    static let diff = """
    --- a/src/lib/components/PayButtons.svelte
    +++ b/src/lib/components/PayButtons.svelte
    @@ -1,6 +1,22 @@
     <script lang="ts">
       import { PaymentElement } from 'svelte-stripe'
    +  import { PaymentRequestButton } from 'svelte-stripe'
    +  export let paymentRequest
    -  export let compact = false
    +  export let compact = true
     </script>
    """

    /// `count` events of one session: turns of a message, reasoning, tool calls with ~1 KiB
    /// results (some with diffs), an approval every few turns, a todo list, assistant text and the
    /// turn's end with a recap.
    static func events(count: Int, sessionId: LocalSessionID = "s1") -> [LocalEvent] {
        var events: [LocalEvent] = []
        events.reserveCapacity(count + 16)
        var turn = 0
        func add(_ body: LocalEventBody, agent: [String] = ["main"]) {
            events.append(LocalEvent(sessionId: sessionId, seq: UInt64(events.count + 1), at: 1_700_000_000_000 + Int64(events.count) * 250,
                                     agentPath: agent, body: body))
        }
        while events.count < count {
            turn += 1
            let t = "t\(turn)"
            add(.message(source: .user, text: "Step \(turn): add Apple Pay to the checkout page and keep the tests green."))
            add(.turnStarted(turnId: t))
            add(.reasoning(turnId: t, text: reasoning))
            add(.todo(turnId: t, items: [
                LocalTodoItem(content: "Read the checkout flow", status: .completed),
                LocalTodoItem(content: "Add the Apple Pay button", status: .inProgress),
                LocalTodoItem(content: "Run the payment tests", status: .pending),
            ]))
            for call in 0..<4 {
                let callId = "c\(turn)_\(call)"
                let agent = call == 3 ? ["main", "explore#2"] : ["main"]
                add(.toolCall(turnId: t, callId: callId, name: call == 1 ? "edit_file" : "run",
                              arguments: call == 1 ? ["path": "src/lib/components/PayButtons.svelte"] : ["command": "pnpm vitest run src/lib/payments"]),
                    agent: agent)
                let detail: JSONValue? = call == 1 ? ["path": "src/lib/components/PayButtons.svelte", "diff": .string(diff)] : nil
                add(.toolResult(turnId: t, callId: callId, status: .ok, output: toolOutput, detail: detail), agent: agent)
            }
            if turn % 3 == 0 {
                add(.approvalRequested(turnId: t, approval: LocalApproval(id: "ap\(turn)", callId: "c\(turn)_1", tool: "edit_file",
                                                                         summary: "Edit PayButtons.svelte (+11 −1)", subject: "src/lib/components/PayButtons.svelte",
                                                                         diff: diff, grantPattern: "src/lib/**")))
                add(.approvalResolved(approvalId: "ap\(turn)", decision: .allowOnce, by: .user))
            }
            add(.assistantText(turnId: t, text: assistantMarkdown))
            add(.turnFinished(turnId: t, outcome: .completed, wrapUp: LocalWrapUp(recap: "Apple Pay shows in checkout; tests pass.", ask: nil, actions: ["Ship it"]),
                              usage: LocalUsage(inputTokens: 48_000, outputTokens: 3_100)))
        }
        return Array(events.prefix(count))
    }

    /// `count` sessions in 40 project folders; every tenth session is a child of the one before.
    static func sessions(count: Int) -> [LocalSessionInfo] {
        (0..<count).map { index in
            let folder = "/Users/avery/code/project-\(index % 40)"
            return LocalSessionInfo(id: String(format: "ses_%04d", index), title: "Session \(index): payments and checkout work",
                                    cwd: folder, parentId: index % 10 == 9 ? String(format: "ses_%04d", index - 1) : nil,
                                    state: index % 7 == 0 ? .running : (index % 11 == 0 ? .waiting : .idle),
                                    model: "d1v-coder", color: UInt8(index % 12), lastSeq: UInt64(index), createdAt: 1_700_000_000_000,
                                    updatedAt: 1_700_000_000_000 + Int64(index) * 1_000, emoji: "🛒", titleSource: .auto,
                                    projectRoot: folder, branch: "feature/\(index)")
        }
    }

    /// `count` tasks spread over `sessions` sessions, a third of them finished.
    static func tasks(count: Int, sessions: Int) -> [LocalTaskInfo] {
        let kinds: [LocalTaskKind] = [.shell, .devServer, .build, .subagent, .monitor]
        return (0..<count).map { index in
            let finished = index % 3 == 0
            return LocalTaskInfo(id: String(format: "task_%05d", index), kind: kinds[index % kinds.count], title: "pnpm dev --port \(3000 + index)",
                                 origin: LocalOrigin(sessionId: String(format: "ses_%04d", index % sessions), turnId: "t1"),
                                 command: "pnpm dev --port \(3000 + index)", cwd: "/Users/avery/code/project-\(index % 40)",
                                 state: finished ? .succeeded : .running, exitCode: finished ? 0 : nil, pid: Int32(40_000 + index),
                                 ports: index % 4 == 0 ? [UInt16(3000 + index % 1000)] : [], cpu: Float(index % 50) / 3, rss: UInt64(100_000_000 + index),
                                 createdAt: 1_700_000_000_000 + Int64(index), startedAt: 1_700_000_000_000 + Int64(index),
                                 endedAt: finished ? 1_700_000_100_000 + Int64(index) : nil)
        }
    }
}

/// Counts how often a set of observable reads is invalidated.
///
/// `sync`: re-armed by the test right after each mutation, so every mutation that touches the
/// reads counts. `async`: re-armed on the next main-actor turn, the way SwiftUI re-reads a view
/// after it was invalidated, so mutations inside one turn count once. `recompute` runs on every
/// invalidation, standing in for the body that would be evaluated again.
@MainActor
final class InvalidationCounter {
    private(set) var count = 0
    private(set) var recomputeSeconds: Double = 0
    private var armed = false
    private let read: @MainActor () -> Void
    private let recompute: (@MainActor () -> Void)?
    private let async: Bool

    init(async: Bool, read: @escaping @MainActor () -> Void, recompute: (@MainActor () -> Void)? = nil) {
        self.async = async
        self.read = read
        self.recompute = recompute
        arm()
    }

    private func arm() {
        armed = true
        withObservationTracking {
            read()
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.count += 1
                self.armed = false
                if self.async {
                    Task { @MainActor in self.rerun() }
                }
            }
        }
    }

    private func rerun() {
        guard !armed else { return }
        if let recompute {
            let start = DispatchTime.now().uptimeNanoseconds
            recompute()
            recomputeSeconds += Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
        }
        arm()
    }

    /// Sync mode: re-arms after a mutation that fired.
    func rearmIfNeeded() {
        if !armed { rerun() }
    }
}

/// CPU time of the calling thread (the main thread when called from the main actor).
func threadCPUSeconds() -> Double {
    var info = thread_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
    let thread = mach_thread_self()
    defer { mach_port_deallocate(mach_task_self_, thread) }
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
    }
    guard result == KERN_SUCCESS else { return 0 }
    return Double(info.user_time.seconds + info.system_time.seconds) + Double(info.user_time.microseconds + info.system_time.microseconds) / 1e6
}

/// CPU time of the whole process.
func processCPUSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
}

func monotonicSeconds() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

/// Prints one result line the report script collects: `PERF <name> <value> <unit>`.
func perf(_ name: String, _ value: Double, _ unit: String) {
    print("PERF \(name) \(String(format: "%.6g", value)) \(unit)")
}

func median(_ values: [Double]) -> Double {
    let sorted = values.sorted()
    guard !sorted.isEmpty else { return 0 }
    return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
}

/// Runs `body` `runs` times and returns the median wall time in seconds.
@MainActor
func medianTime(runs: Int, _ body: () -> Void) -> Double {
    var times: [Double] = []
    for _ in 0..<runs {
        let start = monotonicSeconds()
        body()
        times.append(monotonicSeconds() - start)
    }
    return median(times)
}

/// A scripted connection to the demo daemon whose transport the test can push lines into.
final class CapturedTransport: @unchecked Sendable {
    private let lock = NSLock()
    private var value: ScriptedLocalTransport?
    var transport: ScriptedLocalTransport? {
        lock.lock(); defer { lock.unlock() }
        return value
    }
    func set(_ transport: ScriptedLocalTransport) {
        lock.lock(); value = transport; lock.unlock()
    }
}

/// Pushes `lines` into `transport` from a background thread at `perSecond`, in bursts every 5 ms.
func pushPaced(_ lines: [String], perSecond: Double, into transport: ScriptedLocalTransport) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        Thread.detachNewThread {
            let start = monotonicSeconds()
            var sent = 0
            while sent < lines.count {
                let due = min(lines.count, Int((monotonicSeconds() - start) * perSecond) + 1)
                while sent < due {
                    transport.push(lines[sent])
                    sent += 1
                }
                usleep(5_000)
            }
            continuation.resume()
        }
    }
}
#endif
