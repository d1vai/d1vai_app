package ai.d1v.android.ui

import ai.d1v.android.data.*
import org.json.JSONObject

internal data class MessageBlock(val text: String, val code: Boolean, val language: String = "")

/**
 * Recognize line-delimited fenced code without evaluating Markdown/HTML or starting a WebView.
 * A live unfinished fence is still monospaced. Preserve other text literally, including URLs.
 */
internal fun messageBlocks(text: String): List<MessageBlock> {
    if (!text.contains("```")) return listOf(MessageBlock(text,false))
    val blocks = mutableListOf<MessageBlock>()
    var inside = false
    var language = ""
    val current = StringBuilder()
    val fence = Regex("^\\s{0,3}(`{3,})(.*)$")
    var length = 0
    fun flush() {
        if (current.isNotEmpty()) blocks.add(MessageBlock(current.toString().removeSuffix("\n"),inside,language))
        current.clear()
    }
    text.lineSequence().forEach { line ->
        val match = fence.matchEntire(line)
        if (!inside && match != null) {
            flush()
            inside = true
            length = match.groupValues[1].length
            language = match.groupValues[2].trim().take(48)
        } else if (inside && match != null && match.groupValues[1].length >= length && match.groupValues[2].isBlank()) {
            flush()
            inside = false
            language = ""
        } else current.append(line).append('\n')
    }
    flush()
    return blocks.ifEmpty { listOf(MessageBlock(text,false)) }
}

/** Splits a stored prompt into its text and the image attachments at its end. */
internal fun splitAttachments(text: String): Pair<String, List<String>> {
    val lines = text.split("\n").toMutableList()
    val urls = mutableListOf<String>()
    val image = Regex("^!\\[[^]]*]\\((https?://[^ )]+)\\)$")
    while (lines.isNotEmpty()) {
        val line = lines.last().trim()
        if (line.isEmpty() && (urls.isNotEmpty() || lines.size > 1)) { lines.removeAt(lines.lastIndex); continue }
        val url = image.matchEntire(line)?.groupValues?.get(1) ?: break
        urls.add(0, url)
        lines.removeAt(lines.lastIndex)
    }
    return if (urls.isEmpty()) text to urls else lines.joinToString("\n").trim() to urls
}

/** One row of the list. */
internal sealed interface ChatItem {
    val id: String
    data class User(override val id: String, val text: String, val images: List<String>) : ChatItem
    /** `copy` is set on the answer that closes a turn. */
    data class Answer(override val id: String, val text: String, val copy: String? = null) : ChatItem
    /** Consecutive thinking and tool calls, shown as one quiet line. */
    data class Activity(override val id: String, val steps: List<Step>) : ChatItem
    data class Result(override val id: String, val summary: String, val failed: Boolean, val durationMs: Long?, val copy: String? = null) : ChatItem
    data class Commit(override val id: String, val part: ChatPart.Commit) : ChatItem
    data class Push(override val id: String, val part: ChatPart.Push) : ChatItem
    data class Deployment(override val id: String, val part: ChatPart.Deployment) : ChatItem
    data class Failure(override val id: String, val message: String) : ChatItem
    data class Stopped(override val id: String) : ChatItem
}
/** A thought (`ChatPart.Thinking`) or a call (`ChatPart.Tool`). */
internal data class Step(val id: String, val part: ChatPart)

/**
 * The rows as the list shows them: tool results move into their calls, consecutive calls fold into
 * one group, repeated text and summaries are dropped. Pure, so it runs again on every change.
 */
internal fun chatItems(rows: List<ChatRow>, running: Boolean, parse: (ChatRow) -> List<ChatPart> = ChatParts::of): List<ChatItem> {
    val out = ArrayList<ChatItem>(rows.size)
    val steps = HashMap<String, Step>()
    var turnStart = 0
    val said = HashSet<String>()

    // Steps are kept one per item while building, so a late result can still find its call.
    fun single(step: Step) = ChatItem.Activity(step.id, listOf(step))
    fun update(step: Step, part: ChatPart.Tool) {
        val next = step.copy(part = part)
        val at = out.indexOfLast { it.id == step.id }
        if (at >= 0) out[at] = single(next)
        part.id?.let { steps[it] = next }
    }
    fun lastTool(): Step? = (out.lastIndex downTo turnStart).asSequence()
        .mapNotNull { (out[it] as? ChatItem.Activity)?.steps?.single() }.firstOrNull { it.part is ChatPart.Tool }
    fun settle(status: ToolStatus = ToolStatus.Done) {
        for (i in turnStart until out.size) {
            val step = (out[i] as? ChatItem.Activity)?.steps?.single() ?: continue
            val tool = step.part as? ChatPart.Tool ?: continue
            if (tool.status == ToolStatus.Processing) update(step, tool.copy(status = status))
        }
    }
    fun finishTurn(active: Boolean) {
        if (!active) settle()
        val text = (turnStart until out.size).mapNotNull {
            when (val item = out[it]) {
                is ChatItem.Answer -> item.text
                is ChatItem.Result -> item.summary.takeIf(String::isNotBlank)
                else -> null
            }
        }.joinToString("\n\n")
        if (!active && text.isNotBlank()) {
            var at = (out.lastIndex downTo turnStart).firstOrNull { out[it] is ChatItem.Result }
            if (at != null) out[at] = (out[at] as ChatItem.Result).copy(copy = text)
            else {
                at = (out.lastIndex downTo turnStart).firstOrNull { out[it] is ChatItem.Answer }
                if (at != null) out[at] = (out[at] as ChatItem.Answer).copy(copy = text)
            }
        }
        said.clear()
    }

    rows.forEach { row ->
        if (row.role == "user") {
            finishTurn(false)
            val (text, images) = splitAttachments(row.text)
            out.add(ChatItem.User(row.id, text, images))
            turnStart = out.size
            return@forEach
        }
        parse(row).forEachIndexed { index, part ->
            val id = "${row.id}#$index"
            when (part) {
                is ChatPart.Text -> if (part.text.isNotBlank() && said.add(part.text.trim())) {
                    settle(); out.add(ChatItem.Answer(id, part.text))
                }
                is ChatPart.Thinking -> if (part.text.isNotBlank() &&
                    out.drop(turnStart).none { (it as? ChatItem.Activity)?.steps?.single()?.part == part }) out.add(single(Step(id, part)))
                is ChatPart.Tool -> {
                    val known = part.id?.let(steps::get)
                    val old = known?.part as? ChatPart.Tool
                    if (old != null) {
                        val previous = old.output.orEmpty(); val next = part.output.orEmpty()
                        val merged = when {
                            next.isEmpty() || previous.endsWith(next) -> previous
                            else -> (previous + next).takeLast(20_000)
                        }
                        // A repeated start must not undo a call that already finished.
                        val status = if (part.status == ToolStatus.Processing && old.status != ToolStatus.Processing) old.status else part.status
                        update(known, old.copy(name = part.name.takeIf { it != "tool" } ?: old.name, input = part.input ?: old.input,
                            status = status, output = merged.ifEmpty { null }, failed = old.failed || part.failed))
                    } else {
                        settle()
                        val step = Step(id, part)
                        out.add(single(step))
                        part.id?.let { steps[it] = step }
                    }
                }
                is ChatPart.ToolResult -> {
                    val target = part.id?.let(steps::get) ?: lastTool().takeIf { part.id == null }
                    val tool = target?.part as? ChatPart.Tool
                    if (tool != null) {
                        val text = part.text.trimEnd()
                        val output = listOfNotNull(tool.output?.takeIf { it.isNotBlank() && it != text }, text.takeIf(String::isNotBlank))
                            .joinToString("\n\n").ifEmpty { null }
                        val failed = tool.failed || part.failed
                        update(target, tool.copy(output = output, failed = failed, status = if (failed) ToolStatus.Error else ToolStatus.Done))
                    } else if (part.text.isNotBlank()) {
                        out.add(single(Step(id, ChatPart.Tool(part.id, "output",
                            status = if (part.failed) ToolStatus.Error else ToolStatus.Done, output = part.text, failed = part.failed))))
                    }
                }
                is ChatPart.Commit -> if (out.drop(turnStart).none { (it as? ChatItem.Commit)?.part == part }) out.add(ChatItem.Commit(id, part))
                is ChatPart.Push -> if (out.drop(turnStart).none { (it as? ChatItem.Push)?.part == part }) out.add(ChatItem.Push(id, part))
                is ChatPart.Deployment -> {
                    settle()
                    val at = (out.lastIndex downTo turnStart).firstOrNull { out[it] is ChatItem.Deployment }
                    val old = at?.let { out[it] as ChatItem.Deployment }
                    if (old == null || (old.part.phase == DeployPhase.Succeeded && part.phase.inProgress)) out.add(ChatItem.Deployment(id, part))
                    else out[at] = old.copy(part = part.copy(url = part.url ?: old.part.url))
                }
                is ChatPart.Result -> {
                    settle()
                    val summary = part.summary.takeUnless { it.trim() in said }.orEmpty()
                    if (out.drop(turnStart).none { it is ChatItem.Result }) {
                        // The closing line belongs to the answer, above the cards of what it changed.
                        var at = out.size
                        while (at > turnStart && out[at - 1].let { it is ChatItem.Commit || it is ChatItem.Push }) at--
                        out.add(at, ChatItem.Result(id, summary, part.failed, part.durationMs))
                    }
                }
                is ChatPart.Failure -> {
                    settle(ToolStatus.Error)
                    if ((out.lastOrNull() as? ChatItem.Failure)?.message != part.message) out.add(ChatItem.Failure(id, part.message))
                }
                ChatPart.Cancelled -> {
                    settle(ToolStatus.Stopped)
                    if (out.lastOrNull() !is ChatItem.Stopped) out.add(ChatItem.Stopped(id))
                }
            }
        }
    }
    finishTurn(running)
    return fold(out)
}

private fun fold(items: List<ChatItem>): List<ChatItem> {
    val out = ArrayList<ChatItem>(items.size)
    val keys = HashSet<String>()
    var group: MutableList<Step>? = null
    fun flush() { group?.let { out.add(ChatItem.Activity(it.first().id, it)) }; group = null }
    items.forEach { item ->
        if (item is ChatItem.Activity) (group ?: mutableListOf<Step>().also { group = it }).addAll(item.steps)
        else { flush(); out.add(item) }
    }
    flush()
    // Lazy lists need unique keys, whatever the server sent.
    return out.map { item ->
        if (keys.add(item.id)) item else item.rekey("${item.id}~${keys.size}").also { keys.add(it.id) }
    }
}

private fun ChatItem.rekey(id: String): ChatItem = when (this) {
    is ChatItem.User -> copy(id = id)
    is ChatItem.Answer -> copy(id = id)
    is ChatItem.Activity -> copy(id = id)
    is ChatItem.Result -> copy(id = id)
    is ChatItem.Commit -> copy(id = id)
    is ChatItem.Push -> copy(id = id)
    is ChatItem.Deployment -> copy(id = id)
    is ChatItem.Failure -> copy(id = id)
    is ChatItem.Stopped -> ChatItem.Stopped(id)
}

internal enum class ToolKind { Command, Read, Write, Edit, Search, Web, Todo, Agent, Output, Other }

internal fun toolKind(name: String): ToolKind = when (name.lowercase()) {
    "bash", "shell", "exec", "run_command" -> ToolKind.Command
    "read", "view", "cat" -> ToolKind.Read
    "write", "create" -> ToolKind.Write
    "edit", "multiedit", "str_replace", "apply_patch", "notebookedit" -> ToolKind.Edit
    "grep", "glob", "search", "ls", "list" -> ToolKind.Search
    "webfetch", "websearch", "fetch" -> ToolKind.Web
    "todowrite", "todo" -> ToolKind.Todo
    "task", "agent" -> ToolKind.Agent
    "output" -> ToolKind.Output
    else -> ToolKind.Other
}

private fun inputObject(input: String?): JSONObject? = input?.let { runCatching { JSONObject(it) }.getOrNull() }

/** The most telling argument in one line: the command, the file, the pattern. */
internal fun toolSubject(tool: ChatPart.Tool): String? {
    val input = tool.input ?: return null
    val o = inputObject(input) ?: return input.trim().substringBefore('\n').takeIf(String::isNotEmpty)
    val kind = toolKind(tool.name)
    for (key in listOf("command", "file_path", "path", "pattern", "query", "url", "description", "prompt", "notebook_path", "name")) {
        val value = (o.opt(key) as? String)?.trim()?.substringBefore('\n')?.takeIf(String::isNotEmpty) ?: continue
        val file = kind == ToolKind.Read || kind == ToolKind.Write || kind == ToolKind.Edit
        return if (file && key != "command") value.trimEnd('/').substringAfterLast('/') else value
    }
    return null
}

/** The input as readable text for the opened row. */
internal fun toolInput(tool: ChatPart.Tool): String? {
    val input = tool.input?.takeIf(String::isNotBlank) ?: return null
    val o = inputObject(input) ?: return input
    if (o.length() == 0) return null
    if (o.length() == 1) (o.opt(o.keys().next()) as? String)?.let { return it }
    return o.keys().asSequence().joinToString("\n") { key -> "$key: ${o.opt(key)}" }
}
