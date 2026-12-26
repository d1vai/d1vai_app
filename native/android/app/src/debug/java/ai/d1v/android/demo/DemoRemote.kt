package ai.d1v.android.demo

import ai.d1v.android.remote.*
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.delay
import org.json.JSONArray
import org.json.JSONObject

/**
 * Demo computers, the same made-up ones as the Apple demo: one online and allowed, one offline, one
 * that needs approval (code 482 193). Provide it through `LocalRemoteBackend`. All data is made up.
 */
internal class DemoRemote(
    private var level: Grant = Grant.CONTROL,
    showsPaused: Boolean = false,
    private val empty: Boolean = false,
    /** Stay on the pairing code. */
    private val holdsPairing: Boolean = false,
    /** Refuse every connection with this `RemoteFailure` reason. */
    private val refusal: String? = null,
    private val listFails: Boolean = false,
) : RemoteBackend {
    private val now = System.currentTimeMillis()
    private fun ago(minutes: Long) = now - minutes * 60_000

    private var computers = buildList {
        add(Computer("demo-macbook", "MacBook Pro", "macos", "", true, allowed = true, access = level))
        add(Computer("demo-studio", "Mac Studio", "macos", "", false, lastSeen = ago(26 * 60), allowed = true, access = Grant.CONTROL))
        add(Computer("demo-mini", "Mac mini", "macos", "", true))
        if (showsPaused) add(Computer("demo-air", "MacBook Air", "macos", "", true, paused = true, allowed = true, access = Grant.CONTROL))
    }
    private var limit = if (showsPaused) HostLimit(3, true) else null
    /** Methods received, for tests. */
    val calls = mutableListOf<String>()
    /** What changed a session or was sent to it, with its parameters. */
    val requests = mutableListOf<Pair<String, JSONObject>>()
    /** A method the computer refuses. */
    var refuses: String? = null
    val forgotten = mutableListOf<String>()

    override fun signedIn() = true
    override suspend fun computers(): ComputerList {
        if (listFails) throw java.io.IOException("offline")
        return ComputerList(if (empty) emptyList() else computers, limit, "alex@example.com")
    }
    override suspend fun use(hostId: String) {
        val other = computers.lastOrNull { !it.paused && it.id != hostId }?.id
        computers = computers.map { when (it.id) { hostId -> it.copy(paused = false); other -> it.copy(paused = true); else -> it } }
    }
    override suspend fun forget(hostId: String) {
        forgotten += hostId
        computers = computers.map { if (it.id == hostId) it.copy(allowed = false, access = null) else it }
    }
    override fun remember(hostId: String, access: Grant) {
        computers = computers.map { if (it.id == hostId) it.copy(allowed = true, access = access) else it }
    }
    override suspend fun connect(host: Computer, events: LinkEvents) {
        refusal?.let { throw RemoteFailure(it) }
        if (computers.firstOrNull { it.id == host.id }?.paused == true) throw RemoteFailure("paused")
        if (!host.allowed) {
            events.pairing()
            events.code("482193")
            if (holdsPairing) awaitCancellation()
            delay(3_000)
        }
        events.securing()
        events.ready(rpc)
        awaitCancellation()
    }

    // ---- The daemon -------------------------------------------------------------------------

    private val shop = "/Users/avery/code/bloom-shop"
    private val docs = "/Users/avery/code/bloom-docs"
    private val cli = "/Users/avery/code/bloom-cli"

    private fun session(id: String, emoji: String, title: String, root: String, state: String, preset: String, updated: Long, branch: String) =
        obj("id" to id, "emoji" to emoji, "title" to title, "cwd" to root, "project_root" to root, "state" to state, "preset" to preset,
            "model" to "d1v-coder", "updated_at" to ago(updated), "last_seq" to (if (id == "ses_emails") 0 else 12), "branch" to branch)

    private val sessions = mutableListOf(
        session("ses_checkout", "🛒", "Apple Pay in checkout", shop, "waiting", "ask", 1, "feature/apple-pay"),
        session("ses_docs", "📝", "Fix docs links", docs, "idle", "accept_edits", 25, "main"),
        session("ses_explore", "🔍", "Map payment intents", shop, "idle", "read_only", 30, "explore-2").put("plan", true),
        session("ses_release", "⚡️", "Speed up the release build", cli, "running", "accept_edits", 190, "perf/release-build"),
        session("ses_emails", "🌐", "Order emails in Spanish", shop, "idle", "ask", 2_880, "main"),
    )
    private val events = mutableMapOf<String, MutableList<JSONObject>>()

    private fun event(id: String, minutes: Long, type: String, vararg fields: Pair<String, Any?>): JSONObject {
        val list = events.getOrPut(id) { mutableListOf() }
        return obj("session_id" to id, "seq" to list.size + 1, "at" to ago(minutes), "type" to type, "turn_id" to "t1", *fields).also { list += it }
    }
    private fun call(id: String, minutes: Long, callId: String, name: String, args: JSONObject) =
        event(id, minutes, "tool_call", "call_id" to callId, "name" to name, "arguments" to args)
    private fun result(id: String, minutes: Long, callId: String, output: String, status: String = "ok", detail: JSONObject? = null) =
        event(id, minutes, "tool_result", "call_id" to callId, "status" to status, "output" to output, "detail" to detail)

    private val diff = """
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
        +
        +{#if paymentRequest}
        +  <PaymentRequestButton {paymentRequest} on:paymentmethod />
        +{/if}
    """.trimIndent()

    init {
        val a = "ses_checkout"
        event(a, 40, "message", "source" to obj("kind" to "user"), "text" to "Add Apple Pay to the checkout page and make sure the tests still pass.")
        event(a, 40, "turn_started")
        event(a, 39, "reasoning", "text" to "Checkout renders a Stripe Payment Element. Apple Pay needs a payment request button, so I'll map the payment code first.")
        call(a, 39, "c1", "read_file", obj("path" to "src/routes/checkout/+page.svelte"))
        result(a, 39, "c1", "142 lines")
        event(a, 39, "todo", "items" to todos("in_progress", "pending", "pending"))
        call(a, 36, "c4", "run", obj("command" to "pnpm vitest run src/lib/payments"))
        result(a, 36, "c4", "10 passed")
        event(a, 30, "assistant_text", "text" to "Found three places that create a payment intent:\n\n1. `src/routes/checkout/+page.server.ts` (card)\n2. `src/routes/api/intent/+server.ts` (mobile web)\n3. `src/lib/payments/subscription.ts` (gift subscriptions)\n\nOnly the first one is on the checkout page.")
        event(a, 12, "todo", "items" to todos("completed", "in_progress", "pending"))
        event(a, 12, "task_note", "text" to "`pnpm build` succeeded in 41s.")
        event(a, 2, "assistant_text", "text" to "The checkout only uses the **card** path, so Apple Pay goes next to the Payment Element. I'll add a `PaymentRequestButton` that only shows when the browser supports it.")
        call(a, 2, "c5", "edit_file", obj("path" to "src/lib/components/PayButtons.svelte"))
        event(a, 1, "approval_requested", "approval" to obj("id" to "ap_1", "call_id" to "c5", "tool" to "edit_file",
            "summary" to "Edit PayButtons.svelte (+11 −1)", "subject" to "src/lib/components/PayButtons.svelte", "diff" to diff, "grant_pattern" to "src/lib/**"))

        val b = "ses_docs"
        event(b, 60, "compacted", "summary" to "Set up Astro Starlight under docs/, with the guide and API sections.")
        event(b, 50, "message", "source" to obj("kind" to "user"), "text" to "Fix the broken links in the docs and tell me what's left.")
        event(b, 50, "turn_started")
        call(b, 49, "d1", "run", obj("command" to "pnpm markdownlint docs"))
        result(b, 48, "d1", "docs/guide/install.md:14 MD042/no-empty-links", status = "error")
        call(b, 40, "d2", "edit_file", obj("path" to "docs/guide/install.md"))
        result(b, 40, "d2", "Edited docs/guide/install.md", detail = obj("path" to "docs/guide/install.md", "diff" to
            "@@ -12,7 +12,7 @@\n ## Requirements\n-See [the setup page](../setup.html) for Node versions.\n+See [the setup page](./setup.md) for Node versions."))
        event(b, 30, "assistant_text", "text" to "Fixed six broken links in the install and deploy guides. The preview server is still running on port 4321.")
        event(b, 25, "turn_finished", "outcome" to "completed", "wrap_up" to obj(
            "recap" to "Six broken links are fixed and the preview on :4321 shows the new pages. `markdownlint` still reports two heading warnings that I did not touch.",
            "ask" to "Fix the two heading warnings too?", "actions" to JSONArray().put("Fix them").put("Leave them")))

        val p = "ses_explore"
        event(p, 33, "message", "source" to obj("kind" to "user"), "text" to "Plan how to move all payment intents into one place.")
        event(p, 33, "turn_started", "plan" to true)
        call(p, 32, "p1", "grep", obj("pattern" to "paymentIntents.create"))
        result(p, 32, "p1", "3 matches")
        event(p, 30, "assistant_text", "text" to """
            I looked through the payment code. Here is what I suggest.

            <proposed_plan>
            ## One place for payment intents

            Three files build their own intent today, with different currencies and metadata.

            1. Add `createIntent()` in `src/lib/payments/intent.ts`.
            2. Use it in checkout, in the mobile web route and for gift subscriptions.
            3. Cover amounts, currency and metadata with tests.

            **Not changing:** webhooks and the database.
            </proposed_plan>

            Tell me if subscriptions should stay as they are.
        """.trimIndent())
        event(p, 30, "turn_finished", "outcome" to "completed")

        val r = "ses_release"
        event(r, 3, "message", "source" to obj("kind" to "user"), "text" to "The release build takes nine minutes. Make it faster.")
        event(r, 3, "turn_started")
        event(r, 3, "assistant_text", "text" to "Most of the time goes into linking. I'll try thin LTO and compare.")
        call(r, 2, "r1", "run", obj("command" to "cargo build --release --timings"))
    }

    private fun todos(vararg states: String) = JSONArray().also { list ->
        listOf("Read the checkout flow", "Add the Apple Pay button", "Run the payment tests").forEachIndexed { i, text ->
            list.put(obj("content" to text, "status" to states[i]))
        }
    }

    private fun models(withAgents: Boolean): JSONObject {
        fun model(id: String, name: String, effort: Boolean = false, free: Boolean = false) =
            obj("id" to id, "name" to name, "supports_effort" to effort, "free" to free)
        fun provider(id: String?, name: String, available: Boolean, reason: String?, vararg models: JSONObject) =
            obj("id" to id, "name" to name, "available" to available, "reason" to reason, "models" to JSONArray(models.toList()))
        val providers = JSONArray()
            .put(provider(null, "D1V PAI", true, null, model("kimi-k2.6", "kimi-k2.6", true), model("deepseek-v3.2", "DeepSeek V3.2", true), model("d1v-coder", "d1v-coder")))
            .put(provider("openrouter", "OpenRouter", true, null, model("openai/gpt-5.1", "GPT-5.1", true), model("qwen/qwen3-coder", "Qwen3 Coder", free = true)))
            .put(provider("work-anthropic", "Anthropic (work)", false, "ANTHROPIC_API_KEY is not set", model("claude-sonnet-4-5", "Claude Sonnet 4.5", true)))
        // The computer's own coding agents: the daemon lists them only when asked, and never with an effort.
        if (withAgents) providers
            .put(provider("agent:codex", "Codex · ChatGPT", true, null, model("default", "Codex · ChatGPT · Default"),
                model("gpt-5.1-codex", "GPT-5.1 Codex"), model("gpt-5.1-codex-mini", "GPT-5.1 Codex mini")))
            .put(provider("agent:claude", "Claude Code", true, null, model("default", "Claude Code · Default"),
                model("sonnet", "Sonnet"), model("opus", "Opus"), model("haiku", "Haiku")))
        return obj("providers" to providers, "default" to obj("provider" to "", "model" to "kimi-k2.6"))
    }

    private val rpc = object : Rpc {
        override suspend fun call(method: String, params: JSONObject?): JSONObject {
            calls += method
            val id = params?.optString("session_id").orEmpty()
            val session = sessions.firstOrNull { it.getString("id") == id }
            if (method == "sessions.update" || method == "sessions.send") requests += method to JSONObject(params.toString())
            if (method == refuses) throw RemoteRejected("The computer said no.")
            return when (method) {
                "hello" -> obj("protocol" to 1)
                "remote.self" -> obj("access" to level.wire)
                "sessions.list" -> obj("sessions" to JSONArray(sessions))
                "events.list" -> obj("events" to JSONArray(events[id].orEmpty().filter { params!!.optLong("before_seq").let { b -> b == 0L || it.getLong("seq") < b } }))
                "sessions.get" -> obj("session" to session)
                "models.list" -> models(params?.optBoolean("include_agents") == true)
                "commands.list" -> obj("commands" to JSONArray()
                    .put(obj("name" to "review", "description" to "Review the uncommitted changes"))
                    .put(obj("name" to "release:notes", "description" to "Draft release notes since the last tag")))
                "commands.expand" -> obj("text" to "Review the uncommitted changes.")
                "sessions.create" -> session("ses_new", "🚀", "New session", params!!.getString("cwd"), "idle", params.getString("preset"), 0, "main")
                    .also { sessions += it }.let { obj("session" to it) }
                "sessions.update" -> { params!!.keys().forEach { key -> if (key != "session_id") session?.put(key, params.get(key)) }; session ?: obj() }
                else -> obj()
            }
        }
    }
}
