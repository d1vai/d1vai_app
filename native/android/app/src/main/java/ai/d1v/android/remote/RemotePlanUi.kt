package ai.d1v.android.remote

import ai.d1v.android.R
import ai.d1v.android.ui.*
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Assignment
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp

/** An assistant's reply, with the plan it proposes set apart. */
@Composable internal fun AssistantText(row: Entry) {
    val plan = remember(row.text, row.agent) { row.proposedPlan }
    if (plan == null) MarkdownText(ProposedPlan.plain(row.text))
    else Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(Space.m)) {
        if (plan.before.isNotEmpty()) MarkdownText(ProposedPlan.plain(plan.before))
        PlanCard(plan.plan)
        if (plan.after.isNotEmpty()) MarkdownText(ProposedPlan.plain(plan.after))
    }
}

/** The whole plan, never cut. Its actions are pinned above the composer. */
@Composable private fun PlanCard(plan: String) {
    val colors = MaterialTheme.colorScheme
    Surface(Modifier.fillMaxWidth(), MaterialTheme.shapes.medium, colors.surfaceContainerLowest,
        border = BorderStroke(1.dp, colors.outlineVariant)) {
        Column(Modifier.padding(Space.l), verticalArrangement = Arrangement.spacedBy(Space.m)) {
            Row(Modifier.semantics(mergeDescendants = true) { heading() }, verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Icon(Icons.AutoMirrored.Outlined.Assignment, null, Modifier.size(16.dp), tint = colors.onSurfaceVariant)
                Text(stringResource(R.string.remote_plan_title), style = MaterialTheme.typography.titleSmall, color = colors.onSurfaceVariant)
            }
            MarkdownText(plan)
        }
    }
}

/** The answers to an open plan, and the permission mode it will be carried out in. */
@Composable internal fun PlanActions(preset: String, enabled: Boolean, reason: Int?, change: () -> Unit, start: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    Row(horizontalArrangement = Arrangement.spacedBy(Space.m)) {
        SecondaryButton(stringResource(R.string.remote_plan_change), Modifier.weight(1f), enabled = enabled, onClick = change)
        PrimaryButton(stringResource(R.string.remote_plan_start), Modifier.weight(1f), enabled = enabled, onClick = start)
    }
    val after = presetAfterPlan(preset)
    val name = stringResource(R.string.remote_permission_mode)
    val mode = stringResource(presetLabel(after))
    Row(Modifier.fillMaxWidth().semantics(mergeDescendants = true) { contentDescription = "$name: $mode" },
        horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally), verticalAlignment = Alignment.CenterVertically) {
        Icon(presetIcon(after), null, Modifier.size(14.dp), tint = colors.onSurfaceVariant)
        Text(mode, style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
    }
    if (reason != null) Hint(stringResource(reason))
}

/** By the model and mode buttons while the session plans; a tap ends planning. */
@Composable internal fun PlanningChip(enabled: Boolean, end: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    val off = stringResource(R.string.remote_plan_off)
    val content = if (enabled) colors.onPrimaryContainer else colors.outline
    Box(Modifier.height(48.dp).clickable(enabled, role = Role.Button, onClickLabel = off, onClick = end)
        .semantics { contentDescription = off }, contentAlignment = Alignment.Center) {
        Row(Modifier.clip(CircleShape).background(if (enabled) colors.primaryContainer else colors.surfaceContainer)
            .padding(horizontal = 10.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            Icon(Icons.AutoMirrored.Outlined.Assignment, null, Modifier.size(14.dp), tint = content)
            Text(stringResource(R.string.remote_plan_planning), style = MaterialTheme.typography.labelMedium, color = content, maxLines = 1)
            Icon(Icons.Rounded.Close, null, Modifier.size(14.dp), tint = content)
        }
    }
}
