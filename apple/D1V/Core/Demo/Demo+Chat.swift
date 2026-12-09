#if DEBUG
import Foundation

/// Demo fixtures for project chat: history, a scripted streaming reply, the cloud workspace,
/// models and project files.
///
/// Launch arguments (all optional, DEBUG builds with `-demoMode 1`):
/// - `-demoRoute chat` opens the chat of the first demo project; `chat-empty` opens a project without history.
/// - `-demoWorkspace ready|starting|exhausted` picks the workspace state (default `ready`).
/// - `-demoChatTab chat|preview|code` picks the area shown first.
/// - `-demoChatSend "prompt"` sends a prompt right after launch, to watch the simulated stream.
public enum DemoChat {
    public static var route: String? {
        UserDefaults.standard.string(forKey: "demoRoute")?.lowercased()
    }

    public static var workspaceMode: String {
        UserDefaults.standard.string(forKey: "demoWorkspace")?.lowercased() ?? "ready"
    }

    public static var initialTab: String? {
        UserDefaults.standard.string(forKey: "demoChatTab")?.lowercased()
    }

    public static var autoSendPrompt: String? {
        UserDefaults.standard.string(forKey: "demoChatSend")?.trimmingCharacters(in: .whitespaces).nonEmptyOrNil
    }

    /// The project to open for `-demoRoute`.
    public static var routeProject: Project? {
        switch route {
        case "chat": return DemoData.projects.first
        case "chat-empty": return DemoData.projects.first { $0.id == "demo-4" }
        default: return nil
        }
    }

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var installed = false
        var sessions = 0
        var cancelled = Set<String>()
        var statusCalls = 0
        var model = "anthropic/claude-sonnet-4.5"
        var files = DemoChat.fileContents
    }

    private static let state = State()

    static func isCancelled(_ sessionId: String) -> Bool {
        state.lock.lock(); defer { state.lock.unlock() }
        return state.cancelled.contains(sessionId)
    }

    // MARK: - Fixtures

    public static func install(on server: DemoServer = .shared) {
        state.lock.lock()
        let already = state.installed
        state.installed = true
        state.lock.unlock()
        guard !already else { return }

        server.register(.get, "/api/workspace/status") { _ in
            state.lock.lock(); defer { state.lock.unlock() }
            state.statusCalls += 1
            switch workspaceMode {
            case "exhausted":
                return exhaustedState
            case "starting":
                return state.statusCalls > 3 ? readyState : ["status": "STARTING", "workspace_ready": false]
            default:
                return readyState
            }
        }
        server.register(.post, "/api/workspace/discover") { _ in
            switch workspaceMode {
            case "exhausted":
                throw APIError.workspaceHoursExhausted(message: "Your free plan includes 3 hours of cloud workspace time per month and it is used up.")
            case "starting":
                return ["status": "STARTING", "workspace_ready": false]
            default:
                return readyState
            }
        }

        server.register(.get, "/api/model-config") { _ in
            state.lock.lock(); defer { state.lock.unlock() }
            return ["model": .string(state.model), "available_models": models]
        }
        server.register(.put, "/api/model-config") { request in
            state.lock.lock(); defer { state.lock.unlock() }
            if let model = request.body?["model"]?.stringValue { state.model = model }
            return ["model": .string(state.model)]
        }

        server.register(.get, "/api/projects/{id}/history") { request in
            guard request.params["id"] == "demo-1", request.query["before_ts"] == nil else { return [] }
            return .array(history())
        }
        server.register(.get, "/api/projects/{id}/sessions/active") { _ in nil }
        server.register(.post, "/api/projects/{id}/sessions/execute") { request in
            if workspaceMode == "exhausted" {
                throw APIError.workspaceHoursExhausted(message: "Cloud workspace hours used up.")
            }
            state.lock.lock(); defer { state.lock.unlock() }
            state.sessions += 1
            let session = "demo-session-\(state.sessions)"
            return ["session_id": .string(session), "websocket_url": .string("/api/projects/ws/session/\(session)"),
                    "turn_id": .string("demo-turn-\(state.sessions)")]
        }
        server.register(.post, "/api/projects/sessions/{sid}/cancel") { request in
            state.lock.lock(); defer { state.lock.unlock() }
            let session = request.params["sid"] ?? ""
            state.cancelled.insert(session)
            return ["session_id": .string(session), "cancelled": true]
        }
        server.register(.post, "/api/upload/pic") { _ in
            "https://images.example.com/demo-upload.jpg"
        }

        server.register(.get, "/api/projects/storage/{id}/structure") { _ in fileTree }
        server.register(.post, "/api/projects/storage/{id}/upload") { _ in ["path": "saved"] }
        for depth in 1...6 {
            let pattern = "/api/projects/storage/{id}/files/" + (1...depth).map { "{p\($0)}" }.joined(separator: "/")
            server.register(.get, pattern) { request in
                let path = (1...depth).compactMap { request.params["p\($0)"] }.joined(separator: "/")
                state.lock.lock(); defer { state.lock.unlock() }
                guard let content = state.files[path] else {
                    throw APIError.business(code: 40400, message: "File not found")
                }
                if path.hasSuffix(".png") {
                    return ["path": .string(path), "content": .string(content), "size": .number(Double(content.count * 3 / 4)), "is_binary": true]
                }
                return ["path": .string(path), "content": .string(content), "size": .number(Double(content.utf8.count)), "is_binary": false]
            }
        }
    }

    private static let readyState: JSONValue = ["status": "ACTIVE", "ip": "10.0.4.12", "port": 8080, "workspace_ready": true]

    private static let exhaustedState: JSONValue = [
        "status": "ARCHIVED", "ip": nil, "port": nil, "workspace_ready": false,
        "error_code": "workspace_hours_exhausted",
        "error_message": "Your free plan includes 3 hours of cloud workspace time per month and it is used up.",
    ]

    private static let models: JSONValue = [
        ["id": "anthropic/claude-sonnet-4.5", "name": "Claude Sonnet 4.5", "description": "Balanced speed and quality"],
        ["id": "anthropic/claude-opus-4.5", "name": "Claude Opus 4.5", "description": "Most capable"],
        ["id": "openai/gpt-5.1-codex", "name": "GPT-5.1 Codex", "description": "Long-running coding tasks"],
        ["id": "z-ai/glm-4.6-free", "name": "GLM 4.6", "description": "No-cost tier"],
    ]

    // MARK: - History

    private static func history() -> [JSONValue] {
        let start = Date().addingTimeInterval(-26 * 60)
        var offset = 0.0
        var id = 100
        func row(_ type: String, direction: String = "assistant", text: String? = nil, payload: JSONValue, gap: Double = 6) -> JSONValue {
            offset += gap
            id += 1
            return [
                "id": .number(Double(id)), "project_id": "demo-1", "direction": .string(direction),
                "message_type": .string(type), "message_text": text.map(JSONValue.string) ?? .null, "payload": payload,
                // Zone-less UTC with one-second resolution, like the server; the app hands it back as the paging cursor.
                "created_at": .string(DateParsing.serverTimestamp(start.addingTimeInterval(offset))),
            ]
        }
        func assistant(_ blocks: JSONValue, uuid: String) -> JSONValue {
            ["type": "assistant", "uuid": .string(uuid), "session_id": "demo-session-0", "turn_id": "demo-turn-0",
             "message": ["role": "assistant", "content": blocks]]
        }
        func toolResult(_ id: String, _ text: String, isError: Bool = false) -> JSONValue {
            ["type": "user", "session_id": "demo-session-0", "turn_id": "demo-turn-0",
             "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": .string(id), "content": .string(text), "is_error": .bool(isError)]]]]
        }
        let prompt = "Add a delivery slot picker to checkout. Same-day slots should close at 2 pm, and show which slots are full."

        return [
            row("prompt", direction: "user", text: prompt,
                payload: ["prompt": .string(prompt), "session_id": "demo-session-0", "turn_id": "demo-turn-0",
                          "model": "anthropic/claude-sonnet-4.5", "engine": "codex"]),
            row("assistant", payload: assistant([
                ["type": "thinking", "thinking": "The checkout page lives in app/checkout. I need to see how orders store the delivery date, then add a slot model, an API route that returns availability, and a picker component. Same-day slots need a cutoff check on the server, not only in the UI."],
                ["type": "text", "text": "I'll look at how checkout and orders are set up first."],
            ], uuid: "h-1")),
            row("assistant", payload: assistant([
                ["type": "tool_use", "id": "toolu_h1", "name": "Read", "input": ["file_path": "app/checkout/page.tsx"]],
            ], uuid: "h-2"), gap: 3),
            row("user", payload: toolResult("toolu_h1", "export default async function CheckoutPage() {\n  const cart = await getCart()\n  return <CheckoutForm cart={cart} />\n}"), gap: 1),
            row("assistant", payload: assistant([
                ["type": "tool_use", "id": "toolu_h2", "name": "Grep", "input": ["pattern": "deliveryDate", "path": "app"]],
            ], uuid: "h-3"), gap: 2),
            row("user", payload: toolResult("toolu_h2", "app/checkout/CheckoutForm.tsx:41:  deliveryDate: z.string()\nlib/orders.ts:18:  deliveryDate: string"), gap: 1),
            row("assistant", payload: assistant([
                ["type": "tool_use", "id": "toolu_h3", "name": "Write", "input": ["file_path": "lib/slots.ts", "content": "export const CUTOFF_HOUR = 14"]],
            ], uuid: "h-4"), gap: 8),
            row("user", payload: toolResult("toolu_h3", "File created successfully at: lib/slots.ts"), gap: 1),
            row("assistant", payload: assistant([
                ["type": "tool_use", "id": "toolu_h4", "name": "Edit", "input": ["file_path": "app/checkout/CheckoutForm.tsx", "old_string": "<DateField />", "new_string": "<SlotPicker slots={slots} />"]],
            ], uuid: "h-5"), gap: 9),
            row("user", payload: toolResult("toolu_h4", "The file app/checkout/CheckoutForm.tsx has been updated."), gap: 1),
            row("assistant", payload: assistant([
                ["type": "tool_use", "id": "toolu_h5", "name": "Bash", "input": ["command": "npm run test -- slots", "description": "Run the slot tests"]],
            ], uuid: "h-6"), gap: 5),
            row("user", payload: toolResult("toolu_h5", "> bloom@0.4.0 test\n> vitest run slots\n\n ✓ lib/slots.test.ts (6 tests) 18ms\n\n Test Files  1 passed (1)\n      Tests  6 passed (6)"), gap: 4),
            row("assistant", payload: assistant([["type": "text", "text": .string(summary)]], uuid: "h-7"), gap: 5),
            row("git_commit", payload: ["type": "git_commit", "project_id": "demo-1", "session_id": "demo-session-0",
                                        "message": "Add delivery slot picker with same-day cutoff",
                                        "files": ["lib/slots.ts", "lib/slots.test.ts", "app/api/slots/route.ts", "app/checkout/SlotPicker.tsx", "app/checkout/CheckoutForm.tsx"]], gap: 3),
            row("git_push", payload: ["type": "git_push", "project_id": "demo-1", "session_id": "demo-session-0", "branch": "main", "success": true], gap: 2),
            row("result", payload: ["type": "result", "subtype": "success", "session_id": "demo-session-0", "turn_id": "demo-turn-0",
                                    "result": "Added the delivery slot picker and pushed it to main.", "duration_ms": 74200, "num_turns": 9], gap: 1),
            row("deployment_success", payload: ["type": "deployment_success", "session_id": "demo-session-0",
                                                "payload": ["vercel_url": "https://bloom-preview.d1v.app"]], gap: 48),
        ]
    }

    private static let summary = """
    The slot picker is in place. Here is what changed:

    ## Delivery slots

    - **`lib/slots.ts`** builds the slots for a date and marks the ones that are full.
    - **`app/api/slots/route.ts`** returns availability, so the cutoff is enforced on the server.
    - **`SlotPicker`** replaces the plain date field in checkout.

    Same-day slots close at 2 pm in the shop's time zone:

    ```ts
    export const CUTOFF_HOUR = 14

    export function isSameDayOpen(now: Date, zone: string): boolean {
      const hour = Number(formatInTimeZone(now, zone, "H"))
      return hour < CUTOFF_HOUR // closes at 2 pm
    }
    ```

    | Slot | Capacity | Status |
    | --- | --- | --- |
    | 9 – 12 | 8 orders | Open |
    | 12 – 15 | 8 orders | Full |
    | 15 – 18 | 6 orders | Open |

    1. Pick a date in checkout to see the slots.
    2. Full slots are shown but can't be selected.

    Run `npm run test -- slots` to check the cutoff logic. See the [Vercel docs](https://vercel.com/docs) if you want a different region.
    """

    // MARK: - Simulated stream

    /// The frames of the scripted reply, each with the pause before it in milliseconds.
    static func script(sessionId: String, turnId: String) -> [(delay: Int, frame: JSONValue)] {
        var frames: [(Int, JSONValue)] = []
        func base(_ fields: [String: JSONValue]) -> JSONValue {
            var all = fields
            all["session_id"] = .string(sessionId)
            all["turn_id"] = .string(turnId)
            return .object(all)
        }
        func assistant(_ blocks: JSONValue, uuid: String, delay: Int) {
            frames.append((delay, base(["type": "assistant", "uuid": .string("\(sessionId)-\(uuid)"), "message": ["role": "assistant", "content": blocks]])))
        }
        func result(_ id: String, _ text: String, delay: Int) {
            frames.append((delay, base(["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": .string("\(sessionId)-\(id)"), "content": .string(text)]]]])))
        }
        func stream(_ text: String, firstDelay: Int) {
            var first = true
            var chunk = ""
            for word in text.split(separator: " ", omittingEmptySubsequences: false) {
                chunk += (chunk.isEmpty && first ? "" : " ") + word
                if chunk.count >= 9 {
                    frames.append((first ? firstDelay : 45, base(["type": "content_block_delta", "delta": ["type": "text_delta", "text": .string(chunk)]])))
                    first = false
                    chunk = ""
                }
            }
            if !chunk.isEmpty {
                frames.append((45, base(["type": "content_block_delta", "delta": ["type": "text_delta", "text": .string(chunk)]])))
            }
        }

        frames.append((300, base(["type": "turn_started"])))
        assistant([["type": "thinking", "thinking": "The user wants a change to the storefront. I should find the component, make the edit, run the build to be sure nothing breaks, then summarize."]], uuid: "a1", delay: 700)

        let intro = "I'll find the banner component, update it, and run the build to make sure everything still compiles."
        stream(intro, firstDelay: 500)
        assistant([["type": "text", "text": .string(intro)],
                   ["type": "tool_use", "id": .string("\(sessionId)-t1"), "name": "Glob", "input": ["pattern": "app/**/Banner*.tsx"]]], uuid: "a2", delay: 250)
        result("t1", "app/components/Banner.tsx\napp/components/BannerDismiss.tsx", delay: 900)
        assistant([["type": "tool_use", "id": .string("\(sessionId)-t2"), "name": "Read", "input": ["file_path": "app/components/Banner.tsx"]]], uuid: "a3", delay: 400)
        result("t2", "export function Banner({ message }: { message: string }) {\n  return <div className=\"banner\">{message}</div>\n}", delay: 800)
        assistant([["type": "tool_use", "id": .string("\(sessionId)-t3"), "name": "Edit",
                    "input": ["file_path": "app/components/Banner.tsx", "old_string": "<div className=\"banner\">", "new_string": "<div className=\"banner banner--seasonal\">"]]], uuid: "a4", delay: 600)
        result("t3", "The file app/components/Banner.tsx has been updated.", delay: 1000)
        frames.append((500, base(["type": "tool_start", "tool_call_id": .string("\(sessionId)-t4"), "tool_name": "Bash", "input": ["command": "npm run build"]])))
        for (delay, line) in [(600, "> bloom@0.4.0 build\n> next build\n\n"), (900, "   Creating an optimized production build ...\n"), (1200, " ✓ Compiled successfully\n"), (700, " ✓ Generating static pages (14/14)\n")] {
            frames.append((delay, base(["type": "tool_output_delta", "tool_call_id": .string("\(sessionId)-t4"), "tool_name": "Bash", "delta": .string(line)])))
        }
        frames.append((400, base(["type": "tool_end", "tool_call_id": .string("\(sessionId)-t4"), "tool_name": "Bash", "success": true])))

        let answer = """
        Done. The banner now uses the seasonal style and the build passes.

        ## What changed

        - `Banner.tsx` gets a `banner--seasonal` modifier class.
        - The dismiss button keeps working as before.

        ```tsx
        export function Banner({ message }: { message: string }) {
          return <div className="banner banner--seasonal">{message}</div>
        }
        ```

        | Check | Result |
        | --- | --- |
        | Type check | Passed |
        | Build | 14 pages |

        Tell me if you'd like a different color or an end date for the banner.
        """
        stream(answer, firstDelay: 700)
        frames.append((200, base(["type": "assistant_message", "id": .string("\(sessionId)-final"), "content": [["type": "text", "text": .string(answer)]]])))
        frames.append((700, base(["type": "git_commit", "project_id": "demo-1", "message": "Use seasonal style for the storefront banner", "files": ["app/components/Banner.tsx", "app/globals.css"]])))
        frames.append((600, base(["type": "git_push", "project_id": "demo-1", "branch": "main", "success": true])))
        frames.append((300, base(["type": "result", "subtype": "success", "result": "Updated the storefront banner.", "duration_ms": 21400])))
        frames.append((900, base(["type": "deployment_start", "message": ["framework": "nextjs"]])))
        frames.append((2200, base(["type": "deployment_checking", "payload": ["retry_count": 1]])))
        frames.append((2600, base(["type": "deployment_success", "payload": ["vercel_url": "https://bloom-preview.d1v.app"]])))
        return frames
    }

    // MARK: - Files

    private static func file(_ name: String, size: Int) -> JSONValue {
        ["name": .string(name), "path": .string(name), "is_directory": false, "size": .number(Double(size)), "children": nil]
    }

    private static func folder(_ name: String, _ children: [JSONValue]) -> JSONValue {
        ["name": .string(name), "path": .string(name), "is_directory": true, "size": nil, "children": .array(children)]
    }

    private static let fileTree: JSONValue = folder("bloom-florist", [
        folder("app", [
            folder("api", [folder("slots", [file("route.ts", size: 612)])]),
            folder("checkout", [file("CheckoutForm.tsx", size: 2140), file("SlotPicker.tsx", size: 1320), file("page.tsx", size: 180)]),
            folder("components", [file("Banner.tsx", size: 126)]),
            file("globals.css", size: 880),
            file("layout.tsx", size: 540),
            file("page.tsx", size: 1410),
        ]),
        folder("lib", [file("orders.ts", size: 760), file("slots.test.ts", size: 930), file("slots.ts", size: 690)]),
        folder("public", [file("logo.png", size: 334)]),
        file("README.md", size: 420),
        file("package.json", size: 510),
        file("schema.sql", size: 390),
    ])

    private static let fileContents: [String: String] = [
        "lib/slots.ts": """
        import { formatInTimeZone } from "date-fns-tz"

        // Same-day delivery closes at 2 pm in the shop's time zone.
        export const CUTOFF_HOUR = 14

        export type Slot = {
          id: string
          label: string
          capacity: number
          booked: number
        }

        export function isSameDayOpen(now: Date, zone: string): boolean {
          const hour = Number(formatInTimeZone(now, zone, "H"))
          return hour < CUTOFF_HOUR
        }

        export function isFull(slot: Slot): boolean {
          return slot.booked >= slot.capacity
        }

        export function slotsFor(date: Date): Slot[] {
          return [
            { id: "am", label: "9 – 12", capacity: 8, booked: 3 },
            { id: "noon", label: "12 – 15", capacity: 8, booked: 8 },
            { id: "pm", label: "15 – 18", capacity: 6, booked: 1 },
          ]
        }
        """,
        "lib/slots.test.ts": "import { describe, expect, it } from \"vitest\"\nimport { isFull, isSameDayOpen } from \"./slots\"\n\ndescribe(\"slots\", () => {\n  it(\"closes same-day delivery at 2 pm\", () => {\n    expect(isSameDayOpen(new Date(\"2026-12-09T14:00:00+08:00\"), \"Asia/Singapore\")).toBe(false)\n  })\n\n  it(\"marks a slot full\", () => {\n    expect(isFull({ id: \"a\", label: \"\", capacity: 2, booked: 2 })).toBe(true)\n  })\n})\n",
        "lib/orders.ts": "export type Order = {\n  id: string\n  deliveryDate: string\n  slotId: string\n  total: number\n}\n\nexport async function createOrder(input: Omit<Order, \"id\">): Promise<Order> {\n  // TODO: charge the card before saving\n  return { id: crypto.randomUUID(), ...input }\n}\n",
        "app/api/slots/route.ts": "import { NextResponse } from \"next/server\"\nimport { isSameDayOpen, slotsFor } from \"@/lib/slots\"\n\nexport async function GET(request: Request) {\n  const date = new Date(new URL(request.url).searchParams.get(\"date\") ?? Date.now())\n  const open = isSameDayOpen(new Date(), \"Asia/Singapore\")\n  return NextResponse.json({ open, slots: slotsFor(date) })\n}\n",
        "app/checkout/SlotPicker.tsx": "\"use client\"\n\nimport type { Slot } from \"@/lib/slots\"\n\nexport function SlotPicker({ slots, value, onChange }: { slots: Slot[]; value?: string; onChange: (id: string) => void }) {\n  return (\n    <fieldset className=\"slots\">\n      {slots.map((slot) => (\n        <label key={slot.id} aria-disabled={slot.booked >= slot.capacity}>\n          <input type=\"radio\" checked={value === slot.id} disabled={slot.booked >= slot.capacity} onChange={() => onChange(slot.id)} />\n          {slot.label}\n        </label>\n      ))}\n    </fieldset>\n  )\n}\n",
        "app/checkout/CheckoutForm.tsx": "\"use client\"\n\nimport { useState } from \"react\"\nimport { SlotPicker } from \"./SlotPicker\"\n\nexport function CheckoutForm({ cart, slots }) {\n  const [slot, setSlot] = useState<string>()\n  return (\n    <form>\n      <SlotPicker slots={slots} value={slot} onChange={setSlot} />\n      <button disabled={!slot}>Place order</button>\n    </form>\n  )\n}\n",
        "app/checkout/page.tsx": "export default async function CheckoutPage() {\n  const cart = await getCart()\n  return <CheckoutForm cart={cart} />\n}\n",
        "app/components/Banner.tsx": "export function Banner({ message }: { message: string }) {\n  return <div className=\"banner\">{message}</div>\n}\n",
        "app/globals.css": ":root {\n  --accent: #d6336c;\n}\n\n/* Storefront banner */\n.banner {\n  padding: 12px 16px;\n  background: var(--accent);\n  color: white;\n}\n",
        "app/layout.tsx": "export default function RootLayout({ children }: { children: React.ReactNode }) {\n  return (\n    <html lang=\"en\">\n      <body>{children}</body>\n    </html>\n  )\n}\n",
        "app/page.tsx": "import { Banner } from \"./components/Banner\"\n\nexport default function Home() {\n  return (\n    <main>\n      <Banner message=\"Free same-day delivery before 2 pm\" />\n      <h1>Bloom Florist</h1>\n    </main>\n  )\n}\n",
        "README.md": "# Bloom Florist\n\nOnline shop for a neighborhood florist.\n\n## Develop\n\n```sh\nnpm install\nnpm run dev\n```\n",
        "package.json": "{\n  \"name\": \"bloom\",\n  \"version\": \"0.4.0\",\n  \"private\": true,\n  \"scripts\": {\n    \"dev\": \"next dev\",\n    \"build\": \"next build\",\n    \"test\": \"vitest run\"\n  },\n  \"dependencies\": {\n    \"next\": \"15.1.0\",\n    \"react\": \"19.0.0\"\n  }\n}\n",
        "schema.sql": "-- Delivery slots\nCREATE TABLE slots (\n  id TEXT PRIMARY KEY,\n  label TEXT NOT NULL,\n  capacity INTEGER NOT NULL DEFAULT 8\n);\n\nSELECT id, label FROM slots WHERE capacity > 0 ORDER BY label;\n",
        // A small pink dot.
        "public/logo.png": "iVBORw0KGgoAAAANSUhEUgAAADAAAAAwCAIAAADYYG7QAAAAiklEQVR42u3Yuw2AMBCDYe/EWpmXOahooecRTlHi+JClG+Arzz+ObZc6GGTQHNC6lMgxQEFKMwtDKQ0scDRxEziUOAtkzacJfE3dlAc0VFMxYZbmzZQBRNM8muRBZM3dZJBBBhlkkEF/A/n9KH5hu4DkVoeHYtJtr1g/FPuQaEFTbIyiFdbh3KDLnQ4OEG7YumKdAAAAAElFTkSuQmCC",
    ]
}

/// Plays the scripted reply instead of a WebSocket, and stops when the session is cancelled.
public struct DemoChatStream: ChatStreamProviding {
    public init() {}

    public func frames(sessionId: String, websocketURL: String?) -> AsyncThrowingStream<JSONValue, Error> {
        AsyncThrowingStream { continuation in
            let turn = sessionId.replacingOccurrences(of: "session", with: "turn")
            let task = Task {
                for step in DemoChat.script(sessionId: sessionId, turnId: turn) {
                    var remaining = step.delay
                    while remaining > 0 {
                        try? await Task.sleep(for: .milliseconds(min(remaining, 100)))
                        remaining -= 100
                        if Task.isCancelled { continuation.finish(); return }
                        if DemoChat.isCancelled(sessionId) {
                            continuation.yield(["type": "cancelled", "session_id": .string(sessionId)])
                            continuation.finish()
                            return
                        }
                    }
                    continuation.yield(step.frame)
                }
                try? await Task.sleep(for: .seconds(1))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

extension DemoChat {
    /// Stand-in page for the preview, so demo mode stays off the network.
    static let previewHTML = """
    <!doctype html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <style>
      :root { color-scheme: light dark; --accent: #d6336c; }
      * { box-sizing: border-box; }
      body { margin: 0; font: 16px/1.5 -apple-system, system-ui, sans-serif; }
      .banner { background: var(--accent); color: #fff; padding: 10px 20px; font-size: 14px; text-align: center; }
      header { display: flex; justify-content: space-between; align-items: center; padding: 18px 24px; }
      header strong { font-size: 20px; letter-spacing: -0.01em; }
      nav a { margin-left: 18px; color: inherit; opacity: .7; text-decoration: none; font-size: 14px; }
      .hero { padding: 36px 24px 12px; max-width: 760px; }
      h1 { font-size: 34px; line-height: 1.15; margin: 0 0 10px; letter-spacing: -0.02em; }
      p { margin: 0 0 18px; opacity: .75; }
      .cta { display: inline-block; background: var(--accent); color: #fff; padding: 10px 18px; border-radius: 999px; text-decoration: none; font-weight: 600; }
      .grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(150px, 1fr)); gap: 14px; padding: 24px; }
      .card { border-radius: 14px; padding: 14px; background: rgba(127,127,127,.12); }
      .swatch { height: 96px; border-radius: 10px; margin-bottom: 10px; }
      .card small { opacity: .65; }
      .slots { padding: 0 24px 32px; }
      .slot { display: inline-block; margin: 0 8px 8px 0; padding: 8px 14px; border-radius: 10px; border: 1px solid rgba(127,127,127,.35); font-size: 14px; }
      .slot.full { opacity: .4; text-decoration: line-through; }
    </style>
    </head>
    <body>
      <div class="banner">Free same-day delivery before 2 pm</div>
      <header><strong>Bloom Florist</strong><nav><a href="#">Shop</a><a href="#">Weddings</a><a href="#">Cart (2)</a></nav></header>
      <section class="hero">
        <h1>Fresh flowers, delivered this afternoon.</h1>
        <p>Hand-tied bouquets from our neighborhood studio. Pick a delivery slot at checkout.</p>
        <a class="cta" href="#">Shop bouquets</a>
      </section>
      <section class="grid">
        <div class="card"><div class="swatch" style="background:linear-gradient(135deg,#ffd6e0,#ff8fab)"></div><b>Peony Cloud</b><br><small>$48</small></div>
        <div class="card"><div class="swatch" style="background:linear-gradient(135deg,#ffe8a3,#ffb703)"></div><b>Sunday Tulips</b><br><small>$36</small></div>
        <div class="card"><div class="swatch" style="background:linear-gradient(135deg,#d8f3dc,#74c69d)"></div><b>Eucalyptus Mix</b><br><small>$29</small></div>
        <div class="card"><div class="swatch" style="background:linear-gradient(135deg,#e0c3fc,#8ec5fc)"></div><b>Hydrangea Blue</b><br><small>$52</small></div>
      </section>
      <section class="slots">
        <h3>Delivery today</h3>
        <span class="slot">9 – 12</span><span class="slot full">12 – 15</span><span class="slot">15 – 18</span>
      </section>
    </body>
    </html>
    """
}
#endif
