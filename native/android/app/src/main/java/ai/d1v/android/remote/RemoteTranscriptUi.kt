package ai.d1v.android.remote

import ai.d1v.android.ui.LeftToRight
import ai.d1v.android.R
import ai.d1v.android.ui.*
import android.icu.text.ListFormatter
import androidx.annotation.PluralsRes
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.outlined.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay

@Composable internal fun TranscriptSegment(segment: Segment, live: Boolean, isLast: Boolean, send: ((String) -> Unit)?, waiting: Boolean, openDiff: (FileDiff) -> Unit) {
    val indent = if (segment.rows.first().agent == "main") 0.dp else Space.l
    Box(Modifier.fillMaxWidth().padding(start = indent)) {
        when (segment) {
            is Segment.Steps -> StepsRow(segment.rows, live, openDiff)
            is Segment.Edits -> EditsCard(segment.rows, waiting, openDiff)
            is Segment.Single -> TranscriptRow(segment.row, isLast, send, openDiff)
        }
    }
}

@Composable private fun TranscriptRow(row: Entry, isLast: Boolean, send: ((String) -> Unit)?, openDiff: (FileDiff) -> Unit) {
    val colors = MaterialTheme.colorScheme
    when (row.kind) {
        Kind.USER -> Box(Modifier.fillMaxWidth().padding(start = 48.dp), contentAlignment = Alignment.CenterEnd) {
            SelectionContainer {
                Text(row.text, Modifier.background(colors.primaryContainer, RoundedCornerShape(18.dp)).padding(horizontal = 14.dp, vertical = 9.dp),
                    style = MaterialTheme.typography.bodyLarge)
            }
        }
        Kind.ASSISTANT -> AssistantText(row)
        Kind.FROM_SESSION -> Card {
            Column(Modifier.padding(Space.m), verticalArrangement = Arrangement.spacedBy(Space.xs)) {
                Text(stringResource(R.string.remote_from, row.label.ifBlank { stringResource(R.string.remote_a_session) }),
                    style = MaterialTheme.typography.labelMedium, color = colors.onSurfaceVariant)
                Text(ProposedPlan.plain(row.text), style = MaterialTheme.typography.bodyMedium)
            }
        }
        Kind.SYSTEM -> Marker(Icons.Outlined.Settings, row.text)
        Kind.BACKGROUND -> Disclosure(listOf(stringResource(R.string.remote_background), row.label).filter(String::isNotBlank).joinToString(" · "),
            Icons.Outlined.Inbox) { MarkdownText(ProposedPlan.plain(row.text).ifBlank { stringResource(R.string.remote_no_output) }, style = MaterialTheme.typography.bodyMedium) }
        Kind.TOOL -> row.tool?.let { call ->
            Disclosure(toolTitle(call, call.running), Icons.Outlined.Build, running = false, failed = call.failed) { ToolDetail(call, openDiff) }
        }
        Kind.DECISION -> {
            val allowed = row.label.startsWith("allow")
            Marker(if (allowed) Icons.Rounded.CheckCircleOutline else Icons.Outlined.Cancel, stringResource(when (row.label) {
                "allow_once" -> R.string.remote_allowed_once
                "allow_always" -> R.string.remote_always_allowed
                "reject" -> R.string.remote_rejected
                "cancelled" -> R.string.remote_cancelled
                "unavailable" -> R.string.remote_timed_out
                else -> R.string.remote_answered
            }) + " · " + row.text)
        }
        Kind.TODO -> TodoCard(row.todos)
        Kind.COMPACTED -> Disclosure(stringResource(R.string.remote_compacted), Icons.Outlined.Compress) { Detail(row.text) }
        Kind.WRAP_UP -> Card {
            Column(Modifier.padding(Space.l), verticalArrangement = Arrangement.spacedBy(Space.s)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Icon(Icons.Outlined.Flag, null, Modifier.size(16.dp), tint = colors.onSurfaceVariant)
                    Text(stringResource(R.string.remote_where), style = MaterialTheme.typography.titleSmall, color = colors.onSurfaceVariant)
                }
                MarkdownText(ProposedPlan.plain(row.text))
                val question = row.question
                // The latest question and its answers are pinned above the composer.
                if (question != null && question.prompt.isNotBlank() && !(isLast && question.options.isNotEmpty()))
                    Text(question.prompt, style = MaterialTheme.typography.titleMedium)
                if (isLast && question != null && question.prompt.isBlank() && send != null)
                    question.options.forEach { option -> SmallButton(option) { send(option) } }
            }
        }
        Kind.OUTCOME -> Marker(Icons.Rounded.ErrorOutline, stringResource(when (row.label) {
            "interrupted" -> R.string.remote_turn_interrupted
            "failed" -> R.string.remote_turn_failed
            "step_limit" -> R.string.remote_turn_limit
            else -> R.string.remote_turn_ended
        }))
        Kind.ERROR -> Banner(row.text, Tone.Danger)
        Kind.TASK_NOTE -> row.note?.let { note ->
            Disclosure(note.title, Icons.Outlined.Notifications, failed = note.failed, note = note.status,
                noteColor = if (note.failed) colors.error else colors.outline, lines = 1) {
                if (note.detail.isNotBlank()) CodeBox(note.detail, muted = true) else Detail(note.status)
            }
        }
        // Always grouped, never a row of its own.
        Kind.REASONING -> Unit
    }
}

/** A quiet line between messages. */
@Composable private fun Marker(icon: ImageVector, text: String) {
    val color = MaterialTheme.colorScheme.onSurfaceVariant
    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Icon(icon, null, Modifier.padding(top = 1.dp).size(16.dp), tint = color)
        Text(text, style = MaterialTheme.typography.bodySmall, color = color, maxLines = 3, overflow = TextOverflow.Ellipsis)
    }
}

/** A one-line row that opens into its details. */
@Composable private fun Disclosure(title: String, icon: ImageVector, running: Boolean = false, failed: Boolean = false, note: String? = null,
    noteColor: Color = MaterialTheme.colorScheme.error, lines: Int = 2, detail: @Composable () -> Unit) {
    var open by remember { mutableStateOf(false) }
    val colors = MaterialTheme.colorScheme
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(Space.s)) {
        Row(Modifier.clip(MaterialTheme.shapes.extraSmall).clickable { open = !open }.heightIn(min = 32.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(Space.s)) {
            if (running) CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
            else Icon(if (failed) Icons.Outlined.Cancel else icon, null, Modifier.size(18.dp), tint = if (failed) colors.error else colors.onSurfaceVariant)
            Text(title, Modifier.weight(1f, fill = false), style = MaterialTheme.typography.bodyMedium, color = colors.onSurfaceVariant,
                maxLines = lines, overflow = TextOverflow.Ellipsis)
            if (note != null) Text(note, Modifier.widthIn(max = 180.dp), style = MaterialTheme.typography.bodyMedium, color = noteColor,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
            Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, null, Modifier.size(16.dp).rotate(if (open) 90f else 0f), tint = colors.outline)
        }
        if (open) detail()
    }
}

@Composable private fun Detail(text: String) =
    SelectionContainer { Text(text, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }

/** Monospaced text that scrolls within a bounded box. */
@Composable internal fun CodeBox(text: String, maxHeight: Int = 180, muted: Boolean = false) {
    val colors = MaterialTheme.colorScheme
    Box(Modifier.fillMaxWidth().background(colors.surfaceContainer, MaterialTheme.shapes.extraSmall).heightIn(max = maxHeight.dp)
        .verticalScroll(rememberScrollState())) {
        LeftToRight { SelectionContainer {
            Text(text, Modifier.horizontalScroll(rememberScrollState()).padding(Space.s), softWrap = false,
                style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace, fontSize = 12.sp, lineHeight = 18.sp),
                color = if (muted) colors.onSurfaceVariant else colors.onSurface)
        } }
    }
}

@Composable private fun ToolDetail(call: ToolCall, openDiff: (FileDiff) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
        if (call.subject.isNotBlank()) CodeBox(call.subject)
        if (call.output.isNotBlank()) CodeBox(call.output, muted = true)
        if (call.diff.isNotBlank()) TextButton({ openDiff(FileDiff(call.path, call.diff)) }) { Text(stringResource(R.string.remote_view_changes)) }
    }
}

private fun fileName(path: String) = path.trimEnd('/').substringAfterLast('/').ifEmpty { path }

/** "Read README.md", or while it runs "Reading README.md…". */
@Composable private fun toolTitle(call: ToolCall, running: Boolean): String {
    val command = call.command.trim().substringBefore('\n')
    val (now, done, what) = when (toolKind(call)) {
        StepKind.READ -> Triple(R.string.remote_reading, R.string.remote_read, fileName(call.path))
        StepKind.SEARCH -> Triple(R.string.remote_searching, R.string.remote_searched, call.query)
        StepKind.COMMAND -> Triple(R.string.remote_running, R.string.remote_ran, command.ifEmpty { call.name })
        StepKind.BROWSE -> return stringResource(if (running) R.string.remote_using_browser else R.string.remote_used_browser)
        StepKind.TODO -> return stringResource(if (running) R.string.remote_updating_steps else R.string.remote_updated_steps)
        else -> Triple(R.string.remote_using, R.string.remote_used, call.name.ifEmpty { stringResource(R.string.remote_a_tool) })
    }
    return stringResource(if (running) now else done, what)
}
private fun toolKind(call: ToolCall) = Entry(0, Kind.TOOL, tool = call.copy(diff = "")).step

@Composable private fun stepTitle(row: Entry, running: Boolean): String = when (row.kind) {
    Kind.REASONING -> stringResource(R.string.remote_thought)
    Kind.TASK_NOTE -> row.text.lineSequence().first().replace("`", "")
    else -> row.tool?.let { toolTitle(it, running && it.running) }.orEmpty()
}

private fun stepIcon(kind: StepKind?) = when (kind) {
    StepKind.READ -> Icons.Outlined.Description
    StepKind.SEARCH -> Icons.Rounded.Search
    StepKind.COMMAND -> Icons.Rounded.Terminal
    StepKind.TASK -> Icons.Outlined.Notifications
    StepKind.BROWSE -> Icons.Rounded.Language
    StepKind.APP -> Icons.Outlined.DesktopWindows
    StepKind.TODO -> Icons.Rounded.Checklist
    StepKind.THOUGHT -> Icons.Outlined.Psychology
    else -> Icons.Outlined.Build
}

/** "Read 3 files, ran a command, and thought". */
@Composable private fun summary(rows: List<Entry>): String {
    val parts = rows.groupBy { it.step ?: StepKind.OTHER }.toSortedMap().map { (kind, steps) ->
        val count = steps.size
        @Composable fun many(@PluralsRes id: Int) = pluralStringResource(id, count, count)
        val single = steps.single0()?.tool
        when (kind) {
            StepKind.READ -> single?.path?.takeIf { it.isNotBlank() && it != "." }?.let { stringResource(R.string.remote_sum_read_name, fileName(it)) }
                ?: many(R.plurals.remote_sum_read)
            StepKind.SEARCH -> many(R.plurals.remote_sum_search)
            StepKind.COMMAND -> single?.command?.trim()?.takeIf { it.isNotEmpty() && '\n' !in it && it.length <= 40 }
                ?.let { stringResource(R.string.remote_sum_ran_name, it) } ?: many(R.plurals.remote_sum_command)
            StepKind.TASK -> many(R.plurals.remote_sum_task)
            StepKind.BROWSE -> many(R.plurals.remote_sum_browse)
            StepKind.APP -> many(R.plurals.remote_sum_app)
            StepKind.TODO -> stringResource(R.string.remote_sum_todo)
            StepKind.OTHER -> many(R.plurals.remote_sum_tool)
            StepKind.THOUGHT -> stringResource(R.string.remote_sum_thought)
        }
    }
    val locale = LocalConfiguration.current.locales[0]
    return ListFormatter.getInstance(locale).format(parts).replaceFirstChar { it.titlecase(locale) }
}
private fun List<Entry>.single0() = if (size == 1) first() else null

@Composable private fun StepsRow(rows: List<Entry>, live: Boolean, openDiff: (FileDiff) -> Unit) {
    val current = if (live) rows.lastOrNull { it.tool?.running == true } else null
    val failures = rows.count { it.tool?.failed == true }
    Disclosure(current?.let { stepTitle(it, true) } ?: summary(rows), Icons.Outlined.Layers, running = current != null,
        note = if (failures > 0) pluralStringResource(R.plurals.remote_failed, failures, failures) else null) {
        Card {
            Column(Modifier.padding(horizontal = Space.m, vertical = Space.xs)) {
                rows.forEachIndexed { index, row ->
                    if (index > 0) RowDivider(0.dp)
                    Box(Modifier.padding(vertical = Space.xs)) {
                        Disclosure(stepTitle(row, live), stepIcon(row.step), failed = row.tool?.failed == true) {
                            row.tool?.let { ToolDetail(it, openDiff) } ?: Detail(row.text)
                        }
                    }
                }
            }
        }
    }
}

@Composable private fun EditsCard(rows: List<Entry>, waiting: Boolean, openDiff: (FileDiff) -> Unit) {
    val colors = MaterialTheme.colorScheme
    Card {
        rows.mapNotNull { it.tool }.forEachIndexed { index, call ->
            if (index > 0) RowDivider(IconRowInset)
            val name = fileName(call.path).ifEmpty { stringResource(R.string.remote_files) }
            Row(Modifier.fillMaxWidth().clickable(enabled = call.diff.isNotEmpty()) { openDiff(FileDiff(call.path, call.diff)) }
                .heightIn(min = 48.dp).padding(horizontal = Space.l), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(Space.m)) {
                when {
                    call.running && !waiting -> CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                    call.running || call.status == "denied" -> Icon(Icons.Outlined.PanTool, null, Modifier.size(18.dp), tint = Tone.Warning.colors().content)
                    call.failed -> Icon(Icons.Outlined.Cancel, null, Modifier.size(18.dp), tint = colors.error)
                    else -> Icon(Icons.Outlined.Edit, null, Modifier.size(18.dp), tint = colors.onSurfaceVariant)
                }
                Text(stringResource(if (call.running) R.string.remote_editing else R.string.remote_edited, name), Modifier.weight(1f),
                    style = MaterialTheme.typography.bodyMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
                if (!call.failed && call.diff.isNotEmpty()) LineCounts(call.diff)
                if (call.diff.isNotEmpty()) Chevron()
            }
        }
    }
}

/** The agent's step list. */
@Composable private fun TodoCard(todos: List<Todo>) {
    val colors = MaterialTheme.colorScheme
    Card {
        Column(Modifier.padding(Space.l), verticalArrangement = Arrangement.spacedBy(Space.s)) {
            Row {
                Text(stringResource(R.string.remote_steps), Modifier.weight(1f), style = MaterialTheme.typography.titleSmall, color = colors.onSurfaceVariant)
                Text("${todos.count { it.status == "completed" }}/${todos.size}", style = MaterialTheme.typography.titleSmall, color = colors.onSurfaceVariant)
            }
            todos.forEach { step ->
                val (icon, label, tint) = when (step.status) {
                    "completed" -> Triple(Icons.Rounded.CheckCircle, R.string.remote_step_done, colors.outline)
                    "in_progress" -> Triple(Icons.Rounded.MotionPhotosOn, R.string.remote_step_doing, colors.primary)
                    else -> Triple(Icons.Outlined.Circle, R.string.remote_step_todo, colors.outline)
                }
                Row(horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                    Icon(icon, stringResource(label), Modifier.padding(top = 2.dp).size(16.dp), tint = tint)
                    Text(step.content, style = MaterialTheme.typography.bodyMedium,
                        color = if (step.status == "completed") colors.onSurfaceVariant else colors.onSurface)
                }
            }
        }
    }
}

/** A spinner, what is happening, and for how long. */
@Composable internal fun RunningLine(label: String, since: Long?) {
    val color = MaterialTheme.colorScheme.onSurfaceVariant
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(since) { while (since != null) { now = System.currentTimeMillis(); delay(1_000) } }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s)) {
        CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
        Text(label, style = MaterialTheme.typography.bodyMedium, color = color)
        if (since != null) {
            val seconds = ((now - since) / 1000).coerceIn(0, 359_999).toInt()
            Text(if (seconds < 60) stringResource(R.string.remote_seconds, seconds) else stringResource(R.string.remote_minutes, seconds / 60, seconds % 60),
                style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.outline)
        }
    }
}
