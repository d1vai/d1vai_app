package ai.d1v.android.remote

import ai.d1v.android.R
import ai.d1v.android.ui.*
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp

/** The message field, the model and permission chips, and send or stop. */
@OptIn(ExperimentalLayoutApi::class)
@Composable internal fun Composer(c: RemoteController, field: FocusRequester, changing: Boolean, sent: () -> Unit) {
    val session = c.session ?: return
    val colors = MaterialTheme.colorScheme
    val shell = LocalShell.current
    var choosing by remember { mutableStateOf("") }
    val running = session.working
    val empty = c.draft.isBlank()
    val canSend = !empty && c.mayWrite && !c.busy
    val choice = ModelChoice(session.provider, session.model, session.effort)
    val queued = stringResource(R.string.remote_queued)
    val dictation = rememberDictation(session.id, { c.draft }, c::setText)
    Readable {
        Column(Modifier.fillMaxWidth().padding(horizontal = Space.m, vertical = Space.s), verticalArrangement = Arrangement.spacedBy(Space.s)) {
            if (c.draft.startsWith("/") && c.draft.none(Char::isWhitespace) && c.mayWrite) {
                val found = c.commands.filter { it.name.contains(c.draft.drop(1), ignoreCase = true) }
                if (found.isNotEmpty()) Card {
                    Column(Modifier.heightIn(max = 200.dp).verticalScroll(rememberScrollState())) {
                        found.forEachIndexed { index, command ->
                            if (index > 0) RowDivider()
                            Column(Modifier.fillMaxWidth().clickable { c.setText("/${command.name} ") }.padding(horizontal = Space.l, vertical = Space.s)) {
                                Text("/${command.name}", style = MaterialTheme.typography.bodyLarge, fontFamily = FontFamily.Monospace)
                                if (command.description.isNotBlank()) Text(command.description, style = MaterialTheme.typography.bodySmall,
                                    color = colors.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis)
                            }
                        }
                    }
                }
            }
            Column(Modifier.fillMaxWidth().background(colors.surfaceContainerLowest, RoundedCornerShape(24.dp))
                .padding(start = 14.dp, end = Space.s, top = 12.dp, bottom = Space.xs)) {
                val hint = stringResource(if (dictation?.listening == true) R.string.voice_listening else R.string.remote_message)
                val placeholder = if (changing && dictation?.listening != true) stringResource(R.string.remote_plan_change_hint) else hint
                // A disconnected composer stays useful as a draft; sending is not enabled.
                BasicTextField(c.draft, c::setText, Modifier.fillMaxWidth().focusRequester(field).padding(end = Space.s, bottom = Space.xs).semantics { contentDescription = hint },
                    enabled = c.canDraft, maxLines = 6, textStyle = MaterialTheme.typography.bodyLarge.copy(color = colors.onSurface),
                    cursorBrush = SolidColor(colors.primary), decorationBox = { inner ->
                        Box {
                            if (c.draft.isEmpty()) Text(placeholder, style = MaterialTheme.typography.bodyLarge, color = colors.outline)
                            inner()
                        }
                    })
                if (session.plan) PlanningChip(enabled = c.mayWrite && !c.busy && !c.turnRunning, end = c::endPlanning)
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Row(Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                        Chip(Icons.Rounded.Memory, modelTitle(c.catalog, choice), stringResource(R.string.remote_model),
                            Modifier.weight(1f, fill = false), enabled = c.ready && c.loaded) { choosing = "model" }
                        Chip(presetIcon(session.preset), stringResource(presetLabel(session.preset)), stringResource(R.string.remote_permission_mode),
                            enabled = c.ready && c.loaded, warning = session.preset == "full_access") { choosing = "preset" }
                    }
                    if (dictation != null) MicButton(dictation, enabled = c.canDraft)
                    if (running) RoundButton(Icons.Rounded.Stop, stringResource(R.string.remote_stop), colors.onSurface, colors.surface,
                        enabled = c.mayWrite && !c.busy, onClick = c::interrupt)
                    if (!running || !empty) RoundButton(Icons.Rounded.ArrowUpward, stringResource(R.string.remote_send), colors.primary, colors.onPrimary,
                        enabled = canSend, busy = c.busy) {
                        sent(); c.send(); if (running) shell.say(queued)
                    }
                }
            }
            // A pinned plan gives the reason itself.
            val planPinned = c.openPlan != null && c.timeline.approvals.isEmpty()
            if (c.loaded && !planPinned) writeReason(c.ready, c.grant, session.preset)?.takeIf { c.ready }?.let {
                Hint(stringResource(it), modifier = Modifier.padding(horizontal = Space.s))
            }
        }
    }
    when (choosing) {
        "model" -> ModelSheet(c.catalog, choice, writeReason(c.ready, c.grant, session.preset), { choosing = "" }, c::changeModel)
        "preset" -> PermissionSheet(session.preset, c.computer?.name.orEmpty(), { item ->
            // Lowering the mode of a session is also an action in it.
            writeReason(c.ready, c.grant, session.preset) ?: R.string.remote_r_bypass_full.takeIf { item == "full_access" && c.grant != Grant.FULL }
        }, { choosing = "" }) { item, owner -> c.changePreset(item, owner) }
    }
}

@Composable private fun Chip(icon: ImageVector, value: String, name: String, modifier: Modifier = Modifier, enabled: Boolean, warning: Boolean = false,
    onClick: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    val content = if (warning) Tone.Warning.colors().content else colors.onSurfaceVariant
    Box(modifier.height(48.dp).clickable(enabled, role = Role.Button, onClickLabel = name, onClick = onClick), contentAlignment = Alignment.Center) {
        Row(Modifier.clip(CircleShape).background(if (warning) Tone.Warning.colors().container else colors.surfaceContainer)
            .padding(horizontal = 10.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            Icon(icon, null, Modifier.size(14.dp), tint = content)
            Text(value, Modifier.weight(1f, fill = false), style = MaterialTheme.typography.labelMedium, color = content, maxLines = 1,
                overflow = TextOverflow.Ellipsis)
            Icon(Icons.Rounded.UnfoldMore, null, Modifier.size(12.dp), tint = content.copy(alpha = 0.6f))
        }
    }
}

@Composable private fun RoundButton(icon: ImageVector, label: String, container: Color, content: Color, enabled: Boolean, busy: Boolean = false,
    onClick: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    IconButton(onClick, Modifier.size(48.dp), enabled = enabled) {
        Box(Modifier.size(34.dp).background(if (enabled) container else colors.surfaceContainerHigh, CircleShape), contentAlignment = Alignment.Center) {
            if (busy) CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
            else Icon(icon, label, Modifier.size(20.dp), tint = if (enabled) content else colors.outline)
        }
    }
}
