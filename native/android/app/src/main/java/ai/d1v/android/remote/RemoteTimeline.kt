package ai.d1v.android.remote

import org.json.JSONObject

internal data class Approval(
    val session: String, val id: String, val tool: String, val title: String, val detail: String, val diff: String,
    val localOnly: Boolean, val pattern: String?,
) {
    val canGrant get() = !pattern.isNullOrBlank()
}
internal data class Question(val prompt: String, val options: List<String>)
internal data class ToolCall(
    val id: String, val name: String, val command: String = "", val path: String = "", val query: String = "",
    /** Null while it runs. */
    val status: String? = null, val output: String = "", val diff: String = "",
) {
    val running get() = status == null
    val failed get() = status != null && status != "ok"
    val subject get() = command.ifEmpty { path.ifEmpty { query } }
}
internal data class Todo(val content: String, val status: String)

/** The daemon's note that a background task ended: `Background task "title" (task_1) status.` and its last output. */
internal data class TaskNote(val title: String, val status: String, val detail: String) {
    val failed: Boolean get() {
        val words = status.lowercase()
        if (listOf("fail", "timed out", "lost", "killed").any { it in words }) return true
        return Regex("exit code (-?\\d+)").find(words)?.let { it.groupValues[1] != "0" } == true
    }

    companion object {
        private val head = Regex("Background task \"(.*)\" \\(task_[^)\\s]*\\) (.*)")
        fun parse(text: String): TaskNote? {
            val note = text.trim()
            val match = head.matchEntire(note.substringBefore('\n').trimEnd()) ?: return null
            return TaskNote(match.groupValues[1], match.groupValues[2].removeSuffix("."), note.substringAfter('\n', "").trim())
        }
    }
}

internal enum class Kind { USER, FROM_SESSION, SYSTEM, BACKGROUND, ASSISTANT, REASONING, TOOL, TASK_NOTE, DECISION, TODO, COMPACTED, WRAP_UP, OUTCOME, ERROR }

/**
 * One row of a transcript. `text` is the row's words; `label` is the sender, the decision, the
 * outcome or the background task's name, depending on the kind.
 */
internal data class Entry(
    val seq: Long, val kind: Kind, val text: String = "", val label: String = "", val agent: String = "main", val turn: String = "",
    val tool: ToolCall? = null, val todos: List<Todo> = emptyList(), val question: Question? = null,
    val note: TaskNote? = null,
    /** A message to the agent from someone: a plan before it is no longer waiting for an answer. */
    val said: Boolean = false,
)

internal data class Timeline(
    val rows: Map<Long, Entry> = emptyMap(), val approvals: Map<String, Approval> = emptyMap(), val seen: Long = 0L,
    val question: Question? = null,
    /** When the running turn began, in the computer's clock. */
    val runningSince: Long? = null,
    /** Results whose call is on an older page that is not loaded yet. */
    private val early: Map<String, ToolCall> = emptyMap(),
) {
    /** Loading an older page must never resurrect an approval that has already been resolved. */
    fun prepend(id: String, events: List<JSONObject>): Timeline {
        val history = events.sortedBy { it.optLong("seq") }.fold(Timeline()) { t, ev -> t.append(id, ev) }
        val merged = LinkedHashMap(history.rows)
        rows.forEach { (seq, row) -> merged[seq] = row }
        early.values.forEach { result -> merged.finish(result) }
        // A task's note and its message can fall on different pages.
        val told = HashSet<String>()
        return copy(rows = merged.entries.sortedBy { it.key }.filter { it.value.note == null || told.add(it.value.text) }
            .takeLast(MAX_ROWS).associate { it.key to it.value })
    }

    /** Replay and live events can overlap. Process material in sequence before deriving approvals. */
    fun append(id: String, e: JSONObject): Timeline {
        if (e.optString("session_id") != id) return this
        val seq = e.getLong("seq")
        if (seq <= seen) return this
        val type = e.getString("type")
        val turn = e.text("turn_id")
        val agent = e.optJSONArray("agent_path")?.let { if (it.length() > 1) it.optString(it.length() - 1) else null } ?: "main"
        var approvals = approvals
        var question = question
        var running = runningSince
        var early = early
        // Copied only when this event changes a row.
        var next: LinkedHashMap<Long, Entry>? = null
        fun rows() = next ?: LinkedHashMap(this.rows).also { next = it }
        fun add(row: Entry) {
            // The same background task can arrive as a note and as a message: one line is enough.
            if (row.note != null && this.rows.values.any { it.note != null && it.text == row.text }) return
            rows()[seq] = row.copy(agent = agent, turn = turn)
        }
        when (type) {
            "message" -> { question = null; message(seq, e)?.let { add(it) } }
            "turn_started" -> { question = null; running = e.optLong("at").takeIf { it > 0 } }
            "assistant_text" -> e.text("text").takeIf(String::isNotBlank)?.let { add(Entry(seq, Kind.ASSISTANT, it)) }
            "reasoning" -> e.text("text").takeIf(String::isNotBlank)?.let { add(Entry(seq, Kind.REASONING, it)) }
            "tool_call" -> e.text("call_id").let { call ->
                // Claude Code repeats a long call under an id of its own to say it still runs.
                if ("-heartbeat-" !in call) {
                    val args = e.optJSONObject("arguments") ?: JSONObject()
                    add(Entry(seq, Kind.TOOL, tool = ToolCall(call, e.text("name"), args.text("command"),
                        args.text("path").ifEmpty { args.text("file_path") },
                        args.text("pattern").ifEmpty { args.text("query").ifEmpty { args.text("url").ifEmpty { args.text("brief") } } })))
                }
            }
            "tool_result" -> {
                val detail = e.optJSONObject("detail")
                val result = ToolCall(e.text("call_id"), "", path = detail?.text("path").orEmpty(), status = e.text("status").ifEmpty { "ok" },
                    output = e.text("output").take(MAX_TEXT), diff = detail?.text("diff").orEmpty())
                if (!rows().finish(result)) early = early + (result.id to result)
            }
            "todo" -> {
                val items = e.optJSONArray("items")?.objects().orEmpty().map { Todo(it.text("content"), it.text("status")) }
                val old = this.rows.values.lastOrNull { it.kind == Kind.TODO && it.turn == turn }
                // Shown once, where the turn first wrote it.
                if (old != null) rows()[old.seq] = old.copy(todos = items) else if (items.isNotEmpty()) add(Entry(seq, Kind.TODO, todos = items))
            }
            "approval_requested" -> e.getJSONObject("approval").let { a ->
                val key = a.getString("id")
                approvals = approvals + (key to Approval(id, key, a.text("tool"), a.getString("summary"), a.text("subject"), a.text("diff"),
                    (a.has("local_only") && a.opt("local_only") != false), a.opt("grant_pattern") as? String))
            }
            "approval_resolved" -> e.getString("approval_id").let { key ->
                approvals[key]?.let { add(Entry(seq, Kind.DECISION, it.title, e.text("decision"))) }
                approvals = approvals - key
            }
            "compacted" -> add(Entry(seq, Kind.COMPACTED, e.text("summary")))
            "task_note" -> add(taskNote(seq, e.text("text")))
            "turn_finished" -> {
                approvals = emptyMap(); running = null
                val wrap = e.optJSONObject("wrap_up")
                val outcome = e.text("outcome")
                val ask = wrap?.opt("ask") as? String
                val options = wrap?.optJSONArray("actions")?.let { a -> (0 until a.length()).mapNotNull { a.opt(it) as? String } }.orEmpty().take(8)
                question = if (!ask.isNullOrBlank() && options.isNotEmpty()) Question(ask, options) else null
                if (wrap != null) add(Entry(seq, Kind.WRAP_UP, wrap.text("recap"), question = ask?.let { Question(it, options) } ?: Question("", options)))
                else if (outcome.isNotEmpty() && outcome != "completed") add(Entry(seq, Kind.OUTCOME, label = outcome))
            }
            "error" -> e.text("message").takeIf(String::isNotBlank)?.let { add(Entry(seq, Kind.ERROR, it)) }
        }
        val result = next
        if (result != null) while (result.size > MAX_ROWS) result.remove(result.keys.first())
        return Timeline(result ?: this.rows, approvals, seq, question, running, early)
    }

    private fun message(seq: Long, e: JSONObject): Entry? {
        val text = e.text("text")
        if (text.isBlank()) return null
        val said = e.optJSONObject("source")?.text("kind") != "system"
        return row(seq, e, text).copy(said = said)
    }

    private fun row(seq: Long, e: JSONObject, text: String): Entry {
        if (text.startsWith("<background-result")) {
            val head = text.substringBefore('>')
            val name = Regex("agent=\"([^\"]*)\"").find(head)?.groupValues?.get(1).orEmpty()
            return Entry(seq, Kind.BACKGROUND, text.substringAfter('>').substringBeforeLast("</background-result>").trim(), name)
        }
        val source = e.optJSONObject("source")
        return when (source?.text("kind").orEmpty()) {
            "session" -> Entry(seq, Kind.FROM_SESSION, text, source?.text("title").orEmpty())
            "system" -> if (TaskNote.parse(text) != null) taskNote(seq, text) else Entry(seq, Kind.SYSTEM, text)
            else -> Entry(seq, Kind.USER, text)
        }
    }

    private fun taskNote(seq: Long, text: String) =
        Entry(seq, Kind.TASK_NOTE, text.trim(), note = TaskNote.parse(text)?.let { it.copy(detail = it.detail.take(MAX_TEXT)) })

    companion object {
        const val MAX_ROWS = 2_000
        private const val MAX_TEXT = 6_000
    }
}

private fun LinkedHashMap<Long, Entry>.finish(result: ToolCall): Boolean {
    val row = values.lastOrNull { it.tool?.id == result.id } ?: return false
    val call = row.tool ?: return false
    this[row.seq] = row.copy(tool = call.copy(status = result.status, output = result.output, diff = result.diff,
        path = call.path.ifEmpty { result.path }))
    return true
}

// ---- Grouping -------------------------------------------------------------------------------

/** What a quiet step did; the order is the order of a summary's parts. */
internal enum class StepKind { READ, SEARCH, COMMAND, TASK, BROWSE, APP, TODO, OTHER, THOUGHT }

private val toolSteps: Map<String, StepKind> = buildMap {
    listOf("read", "read_file", "view", "view_file", "cat", "ls", "list", "list_dir", "list_directory", "list_files").forEach { put(it, StepKind.READ) }
    listOf("glob", "grep", "search", "find", "find_files", "codebase_search", "web_search").forEach { put(it, StepKind.SEARCH) }
    listOf("shell", "run", "bash", "exec", "run_command", "task_output").forEach { put(it, StepKind.COMMAND) }
    listOf("web_fetch", "fetch", "browser_open").forEach { put(it, StepKind.BROWSE) }
    listOf("todo", "todo_write", "update_plan", "update_todos").forEach { put(it, StepKind.TODO) }
    put("session_list", StepKind.OTHER)
}
private val editTools = setOf("edit", "write", "apply_patch", "multi_edit", "edit_file", "write_file", "create_file")

/** Null when the row is shown on its own. */
internal val Entry.step: StepKind?
    get() = when (kind) {
        Kind.REASONING -> StepKind.THOUGHT
        // A background task's result has a line of its own, with its name.
        Kind.TASK_NOTE -> StepKind.TASK.takeIf { note == null }
        // A result with a diff changed a file: it gets its own card.
        Kind.TOOL -> tool?.takeIf { it.diff.isEmpty() }?.let {
            toolSteps[it.name] ?: when { it.name.startsWith("chrome_") -> StepKind.BROWSE; it.name.startsWith("computer_") -> StepKind.APP; else -> null }
        }
        else -> null
    }
internal val Entry.isEdit: Boolean get() = tool?.let { it.diff.isNotEmpty() || it.name in editTools } == true

internal sealed interface Segment {
    val rows: List<Entry>
    val key: Long get() = rows.first().seq
    data class Single(val row: Entry) : Segment { override val rows get() = listOf(row) }
    /** Consecutive quiet steps of one agent's turn, shown as one line. */
    data class Steps(override val rows: List<Entry>) : Segment
    /** Consecutive file edits, shown in one card. */
    data class Edits(override val rows: List<Entry>) : Segment
}

internal fun segments(rows: Collection<Entry>): List<Segment> {
    val out = mutableListOf<Segment>()
    for (row in rows) {
        val quiet = row.step != null
        val edit = !quiet && row.isEdit
        val last = out.lastOrNull()
        val previous = last?.rows?.last()
        // A background task's note belongs to no turn: it joins the steps around it.
        val together = previous != null && previous.agent == row.agent &&
            (previous.turn == row.turn || row.kind == Kind.TASK_NOTE || previous.kind == Kind.TASK_NOTE)
        when {
            quiet && last is Segment.Steps && together -> out[out.lastIndex] = Segment.Steps(last.rows + row)
            edit && last is Segment.Edits && together -> out[out.lastIndex] = Segment.Edits(last.rows + row)
            quiet -> out += Segment.Steps(listOf(row))
            edit -> out += Segment.Edits(listOf(row))
            else -> out += Segment.Single(row)
        }
    }
    return out
}

/** Added and removed lines of a unified diff. */
internal fun lineChanges(diff: String): Pair<Int, Int> {
    var added = 0; var removed = 0
    diff.lineSequence().forEach { line ->
        if (line.startsWith("+") && !line.startsWith("+++")) added++
        else if (line.startsWith("-") && !line.startsWith("---")) removed++
    }
    return added to removed
}

/** "/review the api" calls the custom command `review` with "the api". */
internal fun slashCall(text: String, commands: List<SlashCommand>): Pair<String, String>? {
    if (!text.startsWith('/')) return null
    val body = text.drop(1)
    val name = body.takeWhile { !it.isWhitespace() }
    return if (commands.none { it.name == name }) null else name to body.drop(name.length).trim()
}

internal data class ScrollAnchor(val key: Any?, val offset: Int, val newest: Boolean)

/**
 * Where to put a list that draws `keys` newest first under the `below` rows (the streaming answer,
 * the working line), so that what was being read stays where it was. Null to leave the list alone.
 */
internal fun scrollIndex(anchor: ScrollAnchor, keys: List<Long>, below: List<String>): Pair<Int, Int>? {
    if (anchor.newest) return 0 to 0
    val pinned = below.indexOf(anchor.key)
    if (pinned >= 0) return pinned to anchor.offset
    val index = keys.asReversed().indexOf(anchor.key)
    return if (index < 0) null else index + below.size to anchor.offset
}
