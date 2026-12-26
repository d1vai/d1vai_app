package ai.d1v.android.terminal

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Cloud
import androidx.compose.material.icons.rounded.Inventory2
import androidx.compose.material.icons.rounded.Terminal
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import ai.d1v.android.R
import ai.d1v.android.data.D1vClient
import ai.d1v.android.data.ProjectItem
import ai.d1v.android.data.ProjectState
import ai.d1v.android.data.ProjectsCatalog
import ai.d1v.android.ui.*

/** Projects that can be opened in a shell: archived ones are left out, the order is the server's. */
internal fun terminalProjects(all: List<ProjectItem>): List<ProjectItem> = all.filter { it.state != ProjectState.Archived }

/** The Terminal tab: pick the cloud workspace or a project, then start a shell in it. */
@Composable internal fun TerminalPicker(client: D1vClient) {
    val account = client.accountKey ?: return
    var target by remember { mutableStateOf<TerminalTarget?>(null) }
    val chosen = target
    BackHandler(chosen != null) { target = null }
    if (chosen == null) {
        TerminalTargetList(onOpen = { target = it })
    } else {
        Page(chosen.name, { target = null }) {
            Box(Modifier.weight(1f).fillMaxWidth()) { TerminalSessionScreen(client, account, chosen) }
        }
    }
}

@Composable private fun TerminalTargetList(onOpen: (TerminalTarget) -> Unit) {
    val shell = LocalShell.current
    val organization = shell.organizationId
    val projects = rememberLoadable(organization) { terminalProjects(ProjectsCatalog(shell.api).projects(organization)) }
    val workspace = stringResource(R.string.terminal_workspace_title)
    Column(Modifier.fillMaxSize()) {
        LargeTitle(stringResource(R.string.ui_terminal))
        Box(Modifier.weight(1f).fillMaxWidth()) {
            Refreshable(projects) { list -> TerminalTargetsContent(list, workspace, onOpen) }
        }
    }
}

@Composable private fun TerminalTargetsContent(projects: List<ProjectItem>, workspace: String, onOpen: (TerminalTarget) -> Unit) {
    Readable(Modifier.fillMaxSize()) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = Space.l).padding(bottom = Space.xl),
            verticalArrangement = Arrangement.spacedBy(Space.s)) {
            SectionLabel(stringResource(R.string.terminal_cloud_section))
            Card {
                ListRow(
                    title = stringResource(R.string.terminal_workspace_row),
                    subtitle = stringResource(R.string.terminal_workspace_subtitle),
                    leading = { EmojiAvatar(null, 36.dp, Icons.Rounded.Cloud) },
                    trailing = { TerminalGlyph() },
                    onClick = { onOpen(TerminalTarget(null, workspace)) },
                )
            }
            SectionLabel(stringResource(R.string.terminal_projects))
            if (projects.isEmpty()) {
                EmptyState(Icons.Rounded.Inventory2, stringResource(R.string.terminal_no_projects))
            } else {
                Card {
                    projects.forEachIndexed { index, project ->
                        if (index > 0) RowDivider(IconRowInset)
                        ListRow(
                            title = project.name,
                            subtitle = project.summary.ifBlank { null },
                            leading = { EmojiAvatar(project.emoji, 36.dp) },
                            trailing = { TerminalGlyph() },
                            onClick = { onOpen(TerminalTarget(project.id, project.name)) },
                        )
                    }
                }
            }
            Text(stringResource(R.string.terminal_footer), Modifier.padding(horizontal = Space.xs),
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable private fun TerminalGlyph() =
    Icon(Icons.Rounded.Terminal, null, Modifier.size(20.dp), tint = MaterialTheme.colorScheme.outline)
