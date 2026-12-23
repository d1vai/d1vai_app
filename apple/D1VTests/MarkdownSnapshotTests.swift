#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import D1V

/// Renders a reply that uses every Markdown element into PNGs, in light and dark appearance,
/// for a person to look at. Skipped unless `MARKDOWN_SNAPSHOT_DIR` is set
/// (`TEST_RUNNER_MARKDOWN_SNAPSHOT_DIR=… xcodebuild test`).
@MainActor
final class MarkdownSnapshotTests: XCTestCase {
    private var directory: URL? {
        guard let path = ProcessInfo.processInfo.environment["MARKDOWN_SNAPSHOT_DIR"], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    func testSnapshotEveryElement() throws {
        guard let directory else { throw XCTSkip("MARKDOWN_SNAPSHOT_DIR is not set") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let prefix = ProcessInfo.processInfo.environment["MARKDOWN_SNAPSHOT_PREFIX"] ?? "after"
        let styles: [(String, MarkdownStyle, Color)] = [
            ("workbench", .workbench, WorkbenchTheme.page),
            ("chat", .chat, Color(nsColor: .windowBackgroundColor)),
        ]
        for (styleName, style, background) in styles {
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let view = MarkdownView(text: MarkdownFixtures.everyElement)
                    .markdownStyle(style)
                    .padding(24)
                    .frame(width: 900, alignment: .topLeading)
                    .background(background)
                let data = try Self.png(of: view, width: 900, appearance: appearance)
                try data.write(to: directory.appendingPathComponent("\(prefix)-\(styleName)-\(name).png"))
            }
        }
    }

    /// A wrapped cell makes its row taller and never reaches into the next one.
    func testWrappedTableCellsKeepToTheirRow() {
        func height(_ rows: [[String]]) -> CGFloat {
            let table = MarkdownTableView(header: ["A", "B"], rows: rows, alignments: [.leading, .leading], style: .workbench)
            return NSHostingView(rootView: table.frame(width: 800)).fittingSize.height
        }
        let long = Array(repeating: "`北海道大学募集要项+过去问`", count: 14).joined(separator: "、")
        let short = height([["1", "x"], ["2", "x"]]), one = height([["1", long], ["2", "x"]]), two = height([["1", long], ["2", long]])
        XCTAssertGreaterThan(one, short + 60)
        XCTAssertEqual(two - one, one - short, accuracy: 1)
    }

    func testSnapshotGuidesAndPicker() throws {
        guard let directory else { throw XCTSkip("MARKDOWN_SNAPSHOT_DIR is not set") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let long = Array(repeating: "`北海道大学募集要项+过去问`", count: 10).joined(separator: "、")
        let table = "| 类别 | 目录名 (示例) | 数量 |\n|---|---|---|\n| **留学/出愿材料** | \(long) | **15** |\n| **日语学习** | `日语学习资料`、`精听基础`、`托福` | **3** |\n| **课程/学业** | `本学期课程`、`文化人类学笔记`、`文化人类学笔记 pdf`、`数分sql`、`面试`、`面谈` | **6** |\n| **其他** | — | ~6 个目录 + 多个 PDF |"
        let agents = try JSONDecoder().decode([AgentUsage].self, from: Data(#"[{"id":"codex","name":"Codex · ChatGPT","status":"no_credentials","account":"default","accounts":["default"],"windows":[]}]"#.utf8))
        let catalog = LocalModelsListResult(providers: [
            LocalModelProvider(id: nil, name: "PAI", kind: .pai, models: [LocalModelInfo(id: "kimi", name: "Kimi")]),
            LocalModelProvider(id: "agent:codex", name: "Codex · ChatGPT", kind: .agent, models: [LocalModelInfo(id: "default", name: "Codex · ChatGPT · Default")]),
        ], default: nil)
        let guides: [(String, SystemAccessGuide)] = [
            ("guide-1", SystemAccessGuide(granted: [])), ("guide-2", SystemAccessGuide(granted: [], requested: [.accessibility])),
            ("guide-3", SystemAccessGuide(granted: [.accessibility], requested: [.accessibility, .fullDiskAccess])),
            ("guide-4", SystemAccessGuide(granted: [.accessibility, .fullDiskAccess])),
        ]
        guides[2].1.canMute = true
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let page = Color(nsColor: .windowBackgroundColor)
            var pictures: [(String, CGFloat, AnyView)] = guides.map { name, guide in
                (name, 460, AnyView(BypassSystemAccessView(guide: guide, watches: false) { _ in }))
            }
            pictures.append(("table", 800, AnyView(MarkdownView(text: table).markdownStyle(.workbench).padding(20))))
            pictures.append(("picker", 488, AnyView(ModelBrowser(catalog: catalog, choice: LocalModelChoice(provider: "agent:codex", model: "default"),
                                                                 online: true, agents: agents) { _, _ in } footer: { Text(verbatim: " ").frame(height: 40) })))
            pictures.append(("login", 900, AnyView(LoginView().appEnvironment(.demo()).frame(height: 720))))
            pictures.append(("login-browser", 900, AnyView(LoginView().appEnvironment(.demo()).frame(height: 720)
                .overlay { BrowserSignInCard {} onCancel: {} })))
            for (picture, width, view) in pictures {
                let locale = view.environment(\.locale, Locale(identifier: "zh-Hans")).background(page)
                try Self.png(of: locale, width: width, appearance: appearance)
                    .write(to: directory.appendingPathComponent("\(picture)-\(name).png"))
            }
        }
    }

    /// Lays `view` out at `width` in an offscreen window with `appearance` and draws it.
    static func png<V: View>(of view: V, width: CGFloat, appearance: NSAppearance.Name) throws -> Data {
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: appearance)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 400), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: width, height: 400)
        host.layoutSubtreeIfNeeded()
        let height = max(host.fittingSize.height, 100)
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        window.setContentSize(host.frame.size)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
            host.cacheDisplay(in: host.bounds, to: rep)
        }
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }
}

enum MarkdownFixtures {
    /// One reply with every element the renderer knows.
    static let everyElement = #"""
    # Checkout refactor

    I moved payment creation into **one service** so the route handlers stay *thin*. The old helper is ~~deleted~~ gone, and `createIntent(order:)` now lives in `src/lib/payments.ts`. See the [Stripe docs](https://stripe.com/docs) for the API.

    ## What changed

    - Moved `createIntent` out of the route
    - Added retries with exponential backoff
      - First retry after 200 ms
      - Then doubles, up to **5 s**
    - Removed the unused `legacyCharge` helper

    1. Run the migrations
    2. Restart the worker:

       ```bash
       pnpm db:migrate && pm2 restart worker # restarts in place
       ```

    3. Check the logs

    ### Tasks

    - [x] Write the service
    - [x] Update the routes
    - [ ] Add an integration test

    #### Code

    ```swift
    struct PaymentService {
        let client: StripeClient
        /// Creates a payment intent for an order.
        func createIntent(for order: Order) async throws -> Intent {
            let amount = order.total * 100 // cents
            return try await client.create(amount: amount, currency: "usd")
        }
    }
    ```

    ```ts
    export async function createIntent(order: Order): Promise<Intent> {
      const amount = Math.round(order.total * 100); // a deliberately long line that has to scroll sideways instead of wrapping in the block
      return stripe.paymentIntents.create({ amount, currency: "usd" });
    }
    ```

    ```python
    def total(items: list[Item]) -> float:
        # Sum the line items
        return sum(i.price * i.qty for i in items if i.qty > 0)
    ```

    ```json
    { "name": "checkout", "version": 3, "private": true, "tags": ["payments", null] }
    ```

    ```yaml
    services:
      worker:
        image: "d1v/worker:1.4"
        replicas: 2 # scale later
    ```

    ```diff
    @@ -1,4 +1,4 @@
    -const amount = order.total
    +const amount = Math.round(order.total * 100)
     return stripe.create({ amount })
    ```

    > **Note:** the webhook secret moved to `STRIPE_WEBHOOK_SECRET`.
    > Update your `.env` before you deploy.

    | File | Change | Lines |
    |:-----|:------:|------:|
    | `src/lib/payments.ts` | added | +84 |
    | `src/routes/checkout.ts` | simplified | −40 |
    | `src/legacy/charge.ts` | deleted | −120 |

    ---

    That's it. Ask if you want the **integration test** too.
    """#
}
#endif
