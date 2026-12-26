package ai.d1v.android.demo

import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

/** The chat of the demo project: the same conversation as the Apple demo. `demo-4` has none yet. */
internal fun Demo.chatDemo() {
    on("GET", "/api/projects/{id}/history") { call ->
        if (call.params[0] == "demo-4" || call.query("before_ts") != null) "[]" else demoHistory(call.params[0]).toString()
    }
    on("GET", "/api/projects/{id}/sessions/active") { "null" }
    on("POST", "/api/projects/{id}/sessions/execute") {
        """{"session_id":"demo-session-1","websocket_url":"/api/projects/ws/session/demo-session-1","turn_id":"demo-turn-1"}"""
    }
    on("POST", "/api/projects/sessions/{sid}/cancel") { """{"cancelled":true}""" }
    on("POST", "/api/upload/pic") { "\"https://images.d1v.ai/demo-upload.jpg\"" }
    on("GET", "/api/workspace/status") { """{"status":"ACTIVE","ip":"10.0.4.12","port":8080,"workspace_ready":true}""" }
    on("POST", "/api/workspace/discover") { """{"status":"ACTIVE","ip":"10.0.4.12","port":8080,"workspace_ready":true}""" }
    var model = "anthropic/claude-sonnet-4.5"
    fun config() = """{"model":"$model","available_models":[
        {"id":"anthropic/claude-sonnet-4.5","name":"Claude Sonnet 4.5","description":"Balanced speed and quality"},
        {"id":"anthropic/claude-opus-4.5","name":"Claude Opus 4.5","description":"Most capable"},
        {"id":"openai/gpt-5.1-codex","name":"GPT-5.1 Codex","description":"Long-running coding tasks"},
        {"id":"z-ai/glm-4.6-free","name":"GLM 4.6","description":"No-cost tier"}]}"""
    on("GET", "/api/model-config") { config() }
    on("PUT", "/api/model-config") { call -> model = JSONObject(call.body).optString("model", model); """{"model":"$model"}""" }
}

private const val DEMO_PROMPT = "Add a delivery slot picker to checkout. Same-day slots should close at 2 pm, and show which slots are full."

private val DEMO_SUMMARY = """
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
""".trim()

private fun demoHistory(project: String): JSONArray {
    val format = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss", Locale.US).apply { timeZone = TimeZone.getTimeZone("UTC") }
    var time = System.currentTimeMillis() - 26 * 60_000L
    var id = 100
    val rows = JSONArray()
    fun row(type: String, payload: JSONObject, direction: String = "assistant", text: String? = null, gap: Int = 6) {
        time += gap * 1000L
        rows.put(JSONObject().put("id", ++id).put("project_id", project).put("direction", direction).put("message_type", type)
            .putOpt("message_text", text).put("payload", payload).put("created_at", format.format(Date(time))))
    }
    fun payload(type: String) = JSONObject().put("type", type).put("session_id", "demo-session-0")
    fun message(type: String, role: String, vararg blocks: JSONObject) =
        payload(type).put("turn_id", "demo-turn-0").put("message", JSONObject().put("role", role).put("content", JSONArray(blocks.toList())))
    fun block(type: String) = JSONObject().put("type", type)
    fun use(callId: String, name: String, input: JSONObject, gap: Int) =
        row("assistant", message("assistant", "assistant", block("tool_use").put("id", callId).put("name", name).put("input", input)), gap = gap)
    fun result(callId: String, text: String, gap: Int = 1) =
        row("user", message("user", "user", block("tool_result").put("tool_use_id", callId).put("content", text)), gap = gap)

    row("prompt", JSONObject().put("prompt", DEMO_PROMPT).put("session_id", "demo-session-0").put("turn_id", "demo-turn-0"),
        direction = "user", text = DEMO_PROMPT)
    row("assistant", message("assistant", "assistant",
        block("thinking").put("thinking", "The checkout page lives in app/checkout. I need to see how orders store the delivery date, then add a slot model, an API route that returns availability, and a picker component. Same-day slots need a cutoff check on the server, not only in the UI."),
        block("text").put("text", "I'll look at how checkout and orders are set up first.")))
    use("toolu_h1", "Read", JSONObject().put("file_path", "app/checkout/page.tsx"), 3)
    result("toolu_h1", "export default async function CheckoutPage() {\n  const cart = await getCart()\n  return <CheckoutForm cart={cart} />\n}")
    use("toolu_h2", "Grep", JSONObject().put("pattern", "deliveryDate").put("path", "app"), 2)
    result("toolu_h2", "app/checkout/CheckoutForm.tsx:41:  deliveryDate: z.string()\nlib/orders.ts:18:  deliveryDate: string")
    use("toolu_h3", "Write", JSONObject().put("file_path", "lib/slots.ts").put("content", "export const CUTOFF_HOUR = 14"), 8)
    result("toolu_h3", "File created successfully at: lib/slots.ts")
    use("toolu_h4", "Edit", JSONObject().put("file_path", "app/checkout/CheckoutForm.tsx").put("old_string", "<DateField />")
        .put("new_string", "<SlotPicker slots={slots} />"), 9)
    result("toolu_h4", "The file app/checkout/CheckoutForm.tsx has been updated.")
    use("toolu_h5", "Bash", JSONObject().put("command", "npm run test -- slots").put("description", "Run the slot tests"), 5)
    result("toolu_h5", "> bloom@0.4.0 test\n> vitest run slots\n\n ✓ lib/slots.test.ts (6 tests) 18ms\n\n Test Files  1 passed (1)\n      Tests  6 passed (6)", 4)
    row("assistant", message("assistant", "assistant", block("text").put("text", DEMO_SUMMARY)), gap = 5)
    row("git_commit", payload("git_commit").put("message", "Add delivery slot picker with same-day cutoff").put("files",
        JSONArray(listOf("lib/slots.ts", "lib/slots.test.ts", "app/api/slots/route.ts", "app/checkout/SlotPicker.tsx", "app/checkout/CheckoutForm.tsx"))), gap = 3)
    row("git_push", payload("git_push").put("branch", "main").put("success", true), gap = 2)
    row("result", payload("result").put("turn_id", "demo-turn-0").put("subtype", "success")
        .put("result", "Added the delivery slot picker and pushed it to main.").put("duration_ms", 74200), gap = 1)
    row("deployment_success", payload("deployment_success").put("payload", JSONObject().put("vercel_url", "https://bloom-preview.d1v.app")), gap = 48)
    return rows
}
