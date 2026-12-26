package ai.d1v.android.ui

import androidx.annotation.StringRes
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.outlined.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import ai.d1v.android.R
import ai.d1v.android.data.*
import coil.compose.AsyncImage

internal class ChatActions(val copy: (String) -> Unit, val share: (String) -> Unit, val openPreview: () -> Unit)
/** Which rows are opened; kept by the screen so scrolling away does not close them. */
internal class Expansion(val isOpen: (String) -> Boolean, val toggle: (String) -> Unit)

@Composable internal fun ChatItemRow(item: ChatItem, expansion: Expansion, actions: ChatActions) {
    when (item) {
        is ChatItem.User -> UserMessage(item.text, item.images, actions)
        is ChatItem.Answer -> Column(Modifier.fillMaxWidth()) {
            MarkdownText(item.text, Modifier.fillMaxWidth())
            item.copy?.let { Row(Modifier.padding(top = Space.xs).offsetStart()) { AnswerActions(it, actions) } }
        }
        is ChatItem.Activity -> ActivityRows(item, expansion)
        is ChatItem.Result -> ResultRow(item, actions)
        is ChatItem.Commit -> CommitCard(item, expansion)
        is ChatItem.Push -> PushCard(item.part)
        is ChatItem.Deployment -> DeploymentCard(item, expansion, actions)
        is ChatItem.Failure -> Banner(item.message.ifBlank { stringResource(R.string.chat_agent_failed) }, Tone.Danger)
        is ChatItem.Stopped -> Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Icon(Icons.Outlined.StopCircle, null, Modifier.size(16.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
            Grey(stringResource(R.string.chat_stopped))
        }
    }
}

/** Icon buttons carry their own padding; pull the first one back to the text edge. */
private fun Modifier.offsetStart() = this.offset(x = (-10).dp)

@Composable private fun Grey(text: String, modifier: Modifier = Modifier) =
    Text(text, modifier, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)

// ---- The user's message --------------------------------------------------------------------

@OptIn(ExperimentalFoundationApi::class)
@Composable private fun UserMessage(text: String, images: List<String>, actions: ChatActions) {
    var menu by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth().padding(start = 44.dp), horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        if (images.isNotEmpty()) Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            val label = stringResource(R.string.chat_attached_image)
            images.take(ChatImage.MAX_COUNT).forEach { url ->
                Box(Modifier.size(72.dp).clip(MaterialTheme.shapes.small).background(MaterialTheme.colorScheme.surfaceContainer), contentAlignment = Alignment.Center) {
                    Icon(Icons.Outlined.Image, null, tint = MaterialTheme.colorScheme.outline)
                    if (url.startsWith("https://")) AsyncImage(url, label, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
                }
            }
        }
        if (text.isNotEmpty()) Box {
            Bubble(text, Modifier.combinedClickable(onClick = {}, onLongClick = { menu = true }, onLongClickLabel = stringResource(R.string.ui_copy)))
            DropdownMenu(menu, { menu = false }, containerColor = MaterialTheme.colorScheme.surfaceContainerLowest) {
                DropdownMenuItem({ Text(stringResource(R.string.ui_copy)) }, { menu = false; actions.copy(text) },
                    leadingIcon = { Icon(Icons.Rounded.ContentCopy, null, Modifier.size(18.dp)) })
                DropdownMenuItem({ Text(stringResource(R.string.chat_share)) }, { menu = false; actions.share(text) },
                    leadingIcon = { Icon(Icons.Rounded.Share, null, Modifier.size(18.dp)) })
            }
        }
    }
}

@Composable private fun Bubble(text: String, modifier: Modifier = Modifier) {
    Surface(shape = RoundedCornerShape(18.dp), color = MaterialTheme.colorScheme.surfaceContainer) {
        Text(text, modifier.padding(horizontal = 14.dp, vertical = 9.dp), style = MaterialTheme.typography.bodyLarge)
    }
}

/** The prompt before the server has accepted it. */
@Composable internal fun PendingMessage(text: String) {
    Column(Modifier.fillMaxWidth().padding(start = 44.dp), horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(Space.xs)) {
        if (text.isNotEmpty()) Bubble(text)
        Grey(stringResource(R.string.chat_sending))
    }
}

@Composable internal fun WorkingRow() {
    Row(Modifier.semantics(mergeDescendants = true) {}, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s)) {
        CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 2.dp, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Grey(stringResource(R.string.chat_working))
    }
}

// ---- Answer footer -------------------------------------------------------------------------

@Composable private fun AnswerActions(text: String, actions: ChatActions) {
    val tint = MaterialTheme.colorScheme.onSurfaceVariant
    IconButton({ actions.copy(text) }, Modifier.size(40.dp)) { Icon(Icons.Rounded.ContentCopy, stringResource(R.string.ui_copy), Modifier.size(16.dp), tint = tint) }
    IconButton({ actions.share(text) }, Modifier.size(40.dp)) { Icon(Icons.Outlined.Share, stringResource(R.string.chat_share), Modifier.size(16.dp), tint = tint) }
}

@Composable internal fun durationText(millis: Long): String {
    val seconds = ((millis + 500) / 1000).coerceAtLeast(1)
    return if (seconds < 60) stringResource(R.string.chat_seconds, seconds.toInt())
    else stringResource(R.string.chat_minutes, (seconds / 60).toInt(), (seconds % 60).toInt())
}

@Composable private fun ResultRow(item: ChatItem.Result, actions: ChatActions) {
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(Space.xs)) {
        if (item.summary.isNotBlank()) MarkdownText(item.summary, Modifier.fillMaxWidth())
        Row(Modifier.fillMaxWidth().heightIn(min = 32.dp), verticalAlignment = Alignment.CenterVertically) {
            Row(Modifier.weight(1f).semantics(mergeDescendants = true) {}, verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Icon(if (item.failed) Icons.Rounded.Error else Icons.Rounded.CheckCircle, null, Modifier.size(16.dp),
                    tint = if (item.failed) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.tertiary)
                val outcome = stringResource(if (item.failed) R.string.chat_done_errors else R.string.chat_done)
                Grey(item.durationMs?.let { "$outcome · ${durationText(it)}" } ?: outcome)
            }
            item.copy?.let { AnswerActions(it, actions) }
        }
    }
}

// ---- Thinking and tools --------------------------------------------------------------------

private fun toolIcon(kind: ToolKind): ImageVector = when (kind) {
    ToolKind.Command -> Icons.Rounded.Terminal
    ToolKind.Read -> Icons.Outlined.Description
    ToolKind.Write -> Icons.Outlined.NoteAdd
    ToolKind.Edit -> Icons.Outlined.Edit
    ToolKind.Search -> Icons.Rounded.Search
    ToolKind.Web -> Icons.Rounded.Language
    ToolKind.Todo -> Icons.Rounded.Checklist
    ToolKind.Agent -> Icons.Outlined.Group
    ToolKind.Output -> Icons.Rounded.Notes
    ToolKind.Other -> Icons.Outlined.Build
}

@Composable private fun toolLabel(tool: ChatPart.Tool): String {
    val kind = toolKind(tool.name)
    val subject = toolSubject(tool)
    if (kind == ToolKind.Todo) return stringResource(R.string.chat_todos)
    if (kind == ToolKind.Output) return stringResource(R.string.chat_output)
    if (tool.status == ToolStatus.Processing) return stringResource(R.string.chat_running, subject ?: tool.name)
    @StringRes val verb = when (kind) {
        ToolKind.Command -> R.string.chat_ran
        ToolKind.Read -> R.string.chat_read
        ToolKind.Write -> R.string.chat_wrote
        ToolKind.Edit -> R.string.chat_edited
        ToolKind.Search -> R.string.chat_searched
        ToolKind.Web -> R.string.chat_fetched
        ToolKind.Agent -> R.string.chat_delegated
        else -> null
    } ?: return if (subject == null) tool.name else "${tool.name} $subject"
    return stringResource(verb, subject ?: tool.name)
}

/** One quiet line: an icon, what happened, and a chevron right after the words. */
@Composable private fun QuietLine(icon: ImageVector, label: String, open: Boolean, running: Boolean = false, problem: String? = null,
    modifier: Modifier = Modifier, onClick: (() -> Unit)?) {
    val c = MaterialTheme.colorScheme
    val tint = if (problem != null) c.error else c.onSurfaceVariant
    Row(modifier.fillMaxWidth().clip(MaterialTheme.shapes.extraSmall)
        .then(if (onClick != null) Modifier.clickable(role = Role.Button, onClick = onClick) else Modifier)
        .semantics { if (onClick != null) stateDescription = if (open) "▾" else "▸" }
        .heightIn(min = 32.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s)) {
        if (running) CircularProgressIndicator(Modifier.padding(1.dp).size(14.dp), strokeWidth = 2.dp, color = c.onSurfaceVariant)
        else Icon(icon, null, Modifier.size(16.dp), tint = tint)
        Text(label, Modifier.weight(1f, fill = false), style = MaterialTheme.typography.bodyMedium, color = c.onSurfaceVariant,
            maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (problem != null) Text(problem, style = MaterialTheme.typography.bodySmall, color = c.error, maxLines = 1)
        if (onClick != null) Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, null, Modifier.size(16.dp).rotate(if (open) 90f else 0f), tint = c.outline)
    }
}

@Composable private fun ActivityRows(item: ChatItem.Activity, expansion: Expansion) {
    val single = item.steps.singleOrNull()
    if (single != null) return StepRow(single, expansion)
    val calls = item.steps.mapNotNull { it.part as? ChatPart.Tool }
    val running = calls.lastOrNull { it.status == ToolStatus.Processing }
    val failures = calls.count { it.status == ToolStatus.Error }
    val key = "group:${item.id}"
    val open = expansion.isOpen(key)
    Column(Modifier.fillMaxWidth()) {
        val label = when {
            running != null -> toolLabel(running)
            calls.isEmpty() -> stringResource(R.string.chat_thinking)
            calls.size == 1 -> toolLabel(calls.single())
            else -> pluralStringResource(R.plurals.chat_tools, calls.size, calls.size)
        }
        val icon = when {
            calls.isEmpty() -> Icons.Outlined.Psychology
            calls.size == 1 -> toolIcon(toolKind(calls.single().name))
            else -> Icons.Outlined.Build
        }
        QuietLine(icon, label, open, running = running != null,
            problem = if (failures > 0) stringResource(R.string.chat_failed_count, failures) else null) { expansion.toggle(key) }
        if (open) Column(Modifier.padding(start = Space.xl)) { item.steps.forEach { StepRow(it, expansion) } }
    }
}

@Composable private fun StepRow(step: Step, expansion: Expansion) {
    val open = expansion.isOpen(step.id)
    Column(Modifier.fillMaxWidth()) {
        when (val part = step.part) {
            is ChatPart.Thinking -> {
                QuietLine(Icons.Outlined.Psychology, stringResource(R.string.chat_thinking), open) { expansion.toggle(step.id) }
                if (open) {
                    val line = MaterialTheme.colorScheme.outlineVariant
                    SelectionContainer {
                        Grey(part.text, Modifier.padding(start = 7.dp, top = Space.xs, bottom = Space.xs).drawBehind {
                            drawRoundRect(line, Offset.Zero, Size(3.dp.toPx(), size.height), androidx.compose.ui.geometry.CornerRadius(2.dp.toPx()))
                        }.padding(start = 15.dp))
                    }
                }
            }
            is ChatPart.Tool -> {
                val input = toolInput(part)
                val output = part.output?.takeIf(String::isNotBlank)
                QuietLine(toolIcon(toolKind(part.name)), toolLabel(part), open, running = part.status == ToolStatus.Processing,
                    problem = if (part.status == ToolStatus.Error) stringResource(R.string.chat_failed) else null,
                    onClick = if (input == null && output == null) null else ({ expansion.toggle(step.id) }))
                if (open) Column(Modifier.padding(top = Space.xs, bottom = Space.s), verticalArrangement = Arrangement.spacedBy(Space.s)) {
                    input?.let { CodeCard(clipped(it), stringResource(R.string.chat_input_label)) }
                    output?.let { CodeCard(clipped(it), stringResource(if (part.failed) R.string.chat_error_label else R.string.chat_output_label)) }
                }
            }
            else -> Unit
        }
    }
}

/** The end of a long log is the part that matters. */
private fun clipped(text: String): String {
    val lines = text.trimEnd().takeLast(4_000).lines()
    return if (lines.size <= 24 && text.length <= 4_000) lines.joinToString("\n") else "…\n" + lines.takeLast(24).joinToString("\n")
}

// ---- Commit, push, deployment --------------------------------------------------------------

@Composable private fun EventCard(icon: @Composable () -> Unit, trailing: (@Composable () -> Unit)? = null, alignment: Alignment.Vertical = Alignment.CenterVertically,
    content: @Composable ColumnScope.() -> Unit) {
    Card {
        Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = Space.m), horizontalArrangement = Arrangement.spacedBy(Space.m),
            verticalAlignment = alignment) {
            Box(Modifier.size(22.dp), contentAlignment = Alignment.Center) { icon() }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp), content = content)
            trailing?.invoke()
        }
    }
}

@Composable private fun Name(text: String) = Text(text, style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.SemiBold))

@Composable private fun Disclosure(label: String, open: Boolean, toggle: () -> Unit) {
    Row(Modifier.clip(MaterialTheme.shapes.extraSmall).clickable(role = Role.Button, onClick = toggle).heightIn(min = 28.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
        Grey(label)
        Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, null, Modifier.size(16.dp).rotate(if (open) 90f else 0f), tint = MaterialTheme.colorScheme.outline)
    }
}

@Composable private fun CommitCard(item: ChatItem.Commit, expansion: Expansion) {
    val commit = item.part
    val open = expansion.isOpen(item.id)
    EventCard({ Icon(Icons.Rounded.Commit, null, tint = MaterialTheme.colorScheme.primary) }) {
        Grey(stringResource(R.string.chat_committed))
        Name(commit.message.ifBlank { "—" })
        if (commit.files.isNotEmpty()) {
            Disclosure(pluralStringResource(R.plurals.chat_files, commit.files.size, commit.files.size), open) { expansion.toggle(item.id) }
            if (open) commit.files.forEach {
                Text(it, style = MaterialTheme.typography.bodySmall.copy(fontFamily = androidx.compose.ui.text.font.FontFamily.Monospace),
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

@Composable private fun PushCard(push: ChatPart.Push) {
    EventCard({
        Icon(if (push.success) Icons.Rounded.ArrowCircleUp else Icons.Rounded.Error, null,
            tint = if (push.success) MaterialTheme.colorScheme.tertiary else MaterialTheme.colorScheme.error)
    }) {
        Name(if (push.success) stringResource(R.string.chat_pushed, push.branch.ifBlank { "main" }) else stringResource(R.string.chat_push_failed))
        if (!push.success) push.error?.takeIf(String::isNotBlank)?.let { Grey(it) }
    }
}

@Composable private fun DeploymentCard(item: ChatItem.Deployment, expansion: Expansion, actions: ChatActions) {
    val status = item.part
    val c = MaterialTheme.colorScheme
    val open = expansion.isOpen(item.id)
    val title = stringResource(when (status.phase) {
        DeployPhase.Started -> R.string.chat_deploying
        DeployPhase.Checking -> R.string.chat_checking
        DeployPhase.Fixing -> R.string.chat_fixing
        DeployPhase.Succeeded -> R.string.chat_deployed
        DeployPhase.Failed -> R.string.chat_deploy_failed
        DeployPhase.GaveUp -> R.string.chat_deploy_gave_up
    })
    val detail = when (status.phase) {
        DeployPhase.Succeeded -> status.url?.removePrefix("https://")?.trimEnd('/')
        DeployPhase.Failed -> status.retry?.let { retry -> status.maxRetries?.let { stringResource(R.string.chat_retry_of, retry, it) }
            ?: stringResource(R.string.chat_attempt, retry) }
        else -> status.retry?.takeIf { it > 0 }?.let { stringResource(R.string.chat_attempt, it) }
    }
    Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
        // Beside the button the title wraps badly on a phone, so there it goes underneath.
        val narrow = LocalConfiguration.current.screenWidthDp < 380
        val button: (@Composable () -> Unit)? = if (status.phase != DeployPhase.Succeeded) null
            else ({ SmallButton(stringResource(R.string.chat_open_preview), onClick = actions.openPreview) })
        EventCard({
            when {
                status.phase.inProgress -> CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                status.phase == DeployPhase.Succeeded -> Icon(Icons.Rounded.Verified, null, tint = c.tertiary)
                else -> Icon(Icons.Rounded.Error, null, tint = c.error)
            }
        }, trailing = button.takeUnless { narrow }, alignment = if (narrow && button != null) Alignment.Top else Alignment.CenterVertically) {
            Name(title)
            detail?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis) }
            if (!status.detail.isNullOrBlank()) Disclosure(stringResource(R.string.chat_build_log), open) { expansion.toggle(item.id) }
            if (narrow) button?.let { Box(Modifier.padding(top = Space.xs)) { it() } }
        }
        if (open) status.detail?.let { CodeCard(clipped(it), stringResource(R.string.chat_build_log)) }
    }
}
