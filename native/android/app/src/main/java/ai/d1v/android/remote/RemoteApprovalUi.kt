package ai.d1v.android.remote

import ai.d1v.android.R
import ai.d1v.android.ui.*
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/** A card over the composer, never taller than `maxHeight`. */
@Composable internal fun PinnedCard(maxHeight: Dp, border: Boolean = true, content: @Composable ColumnScope.() -> Unit) {
    Surface(Modifier.fillMaxWidth().heightIn(max = maxHeight), RoundedCornerShape(20.dp), MaterialTheme.colorScheme.surfaceContainerLowest,
        border = if (border) BorderStroke(1.dp, Tone.Warning.colors().content.copy(alpha = 0.4f)) else null) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(Space.l), verticalArrangement = Arrangement.spacedBy(Space.m), content = content)
    }
}

/**
 * What the agent asks to do, with the answers. "Always allow" lasts beyond this request, so it is
 * shown only with Full Control and asks once more.
 */
@Composable internal fun ApprovalCard(approval: Approval, more: Int, computer: String, full: Boolean, enabled: Boolean,
    openDiff: (FileDiff) -> Unit, respond: (String) -> Unit) {
    var always by remember(approval.id) { mutableStateOf(false) }
    val colors = MaterialTheme.colorScheme
    val waiting = stringResource(R.string.remote_approval)
    Row(Modifier.semantics(mergeDescendants = true) { heading(); contentDescription = waiting }, verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Space.s)) {
        Icon(Icons.Rounded.PanTool, null, Modifier.size(20.dp), tint = Tone.Warning.colors().content)
        Text(approval.title, Modifier.weight(1f), style = MaterialTheme.typography.titleMedium)
        if (more > 0) Text(stringResource(R.string.remote_more_waiting, more), style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
    }
    if (approval.detail.isNotBlank()) CodeBox(approval.detail, maxHeight = 96)
    if (approval.diff.isNotBlank()) Row(Modifier.fillMaxWidth().clip(MaterialTheme.shapes.extraSmall)
        .clickable { openDiff(FileDiff(approval.detail, approval.diff)) }.heightIn(min = 36.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Space.s)) {
        Icon(Icons.Outlined.Description, null, Modifier.size(18.dp), tint = colors.primary)
        Text(stringResource(R.string.remote_view_changes), Modifier.weight(1f), style = MaterialTheme.typography.labelLarge, color = colors.primary)
        LineCounts(approval.diff)
    }
    if (approval.localOnly) Hint(stringResource(R.string.remote_confirm_on, computer), Icons.Outlined.DesktopWindows)
    else {
        Row(horizontalArrangement = Arrangement.spacedBy(Space.m)) {
            SecondaryButton(stringResource(R.string.remote_dont_allow), Modifier.weight(1f), enabled = enabled) { respond("reject") }
            PrimaryButton(stringResource(R.string.remote_allow_once), Modifier.weight(1f), enabled = enabled) { respond("allow_once") }
        }
        if (full && approval.canGrant) TextButton({ always = true }, Modifier.fillMaxWidth(), enabled = enabled) {
            Text(stringResource(R.string.remote_always_allow))
        }
    }
    if (always) Confirm(stringResource(R.string.remote_always_title),
        stringResource(R.string.remote_always_detail, approval.tool, approval.pattern.orEmpty()), stringResource(R.string.remote_always_allow),
        close = { always = false }) { always = false; respond("allow_always") }
}

/** The question a turn ended with; a tap on an answer sends it. */
@OptIn(ExperimentalLayoutApi::class)
@Composable internal fun QuestionCard(question: Question, enabled: Boolean, dismiss: () -> Unit, answer: (String) -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(question.prompt, Modifier.weight(1f), style = MaterialTheme.typography.titleMedium)
        IconAction(Icons.Rounded.Close, stringResource(R.string.remote_dismiss), onClick = dismiss)
    }
    FlowRow(horizontalArrangement = Arrangement.spacedBy(Space.s), verticalArrangement = Arrangement.spacedBy(Space.s)) {
        question.options.forEach { option -> SmallButton(option, enabled = enabled) { answer(option) } }
    }
}
