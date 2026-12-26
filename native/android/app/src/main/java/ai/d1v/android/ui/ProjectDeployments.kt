package ai.d1v.android.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ai.d1v.android.R
import ai.d1v.android.data.DeployState
import ai.d1v.android.data.Deployment
import ai.d1v.android.data.ProjectAdmin
import kotlinx.coroutines.delay

internal enum class DeploymentFilter(val label: Int) { ALL(R.string.project_filter_all), PREVIEW(R.string.project_preview), PRODUCTION(R.string.project_production) }

@Composable internal fun ProjectDeploymentsScreen(id: String) {
    val nav = LocalShell.current.nav
    val admin = rememberAdmin(id)
    val run = rememberProjectRun(id)
    val data = rememberLoadable(id, "deployments") { admin.deployments() }
    val project = rememberLoadable(id, "deploy-project") { admin.project() }
    OnRunChange(run) { data.reload(); project.reload() }
    var filter by androidx.compose.runtime.saveable.rememberSaveable { mutableStateOf(DeploymentFilter.ALL) }
    var release by remember { mutableStateOf(false) }
    var opened by remember { mutableStateOf<Deployment?>(null) }
    val preview = stringResource(R.string.project_deploy_preview)
    val toProduction = stringResource(R.string.project_release_to_production)
    val filters = DeploymentFilter.entries.map { it to stringResource(it.label) }

    Page(stringResource(R.string.ui_deployments), { nav.pop() }, project.value?.name, actions = {
        OverflowMenu(filters.map { (value, label) ->
            MenuItem(label, if (value == filter) Icons.Rounded.Check else Icons.Rounded.Remove) { filter = value }
        }, if (filter == DeploymentFilter.ALL) Icons.Rounded.FilterList else Icons.Rounded.FilterListOff, stringResource(R.string.project_filter))
        OverflowMenu(listOf(
            MenuItem(preview, Icons.Rounded.RocketLaunch, enabled = !run.previewRunning) { run.deployPreview() },
            MenuItem(toProduction, Icons.Rounded.Publish) { release = true },
        ), Icons.Rounded.RocketLaunch, stringResource(R.string.project_deploy), busy = run.previewRunning)
    }) {
        Refreshable(data) { all ->
            val visible = all.filter {
                when (filter) { DeploymentFilter.ALL -> true; DeploymentFilter.PREVIEW -> !it.production; DeploymentFilter.PRODUCTION -> it.production }
            }
            ScrollBody {
                PreviewBanner(run)
                ReleaseBanner(run) { release = true }
                if (all.isEmpty()) {
                    EmptyState(Icons.Rounded.RocketLaunch, stringResource(R.string.project_no_deployments),
                        stringResource(R.string.project_no_deployments_message),
                        action = preview.takeUnless { run.previewRunning }) { run.deployPreview() }
                } else if (visible.isEmpty()) {
                    EmptyState(Icons.Rounded.FilterList, stringResource(R.string.project_no_matching_deployments))
                } else {
                    if (filter != DeploymentFilter.ALL) SectionLabel(stringResource(filter.label))
                    Card {
                        visible.forEachIndexed { index, deployment ->
                            if (index > 0) RowDivider()
                            DeploymentRow(deployment) { opened = deployment }
                        }
                    }
                }
            }
        }
    }
    // The sheet follows the list, so a finished build stops the log from polling.
    opened?.let { chosen ->
        DeploymentSheet(admin, data.value?.firstOrNull { it.id == chosen.id } ?: chosen, data::reload) { opened = null }
    }
    if (release) ReleaseSheet(run, id, project.value?.name.orEmpty(), project.value?.productionUrl) { release = false }
    HoursLimit(run)
}

/** What was deployed, one quiet line about it, and how it went. */
@Composable internal fun DeploymentRow(deployment: Deployment, onClick: () -> Unit) {
    val environment = stringResource(if (deployment.production) R.string.project_production else R.string.project_preview)
    val line = listOfNotNull(environment, deployment.branch, deployment.shortSha, relativeTime(deployment.createdAt)).joinToString(" · ")
    ListRow(deployment.title ?: deployment.shortSha ?: stringResource(R.string.project_deployment), subtitle = line,
        trailing = { DeployStatePill(deployment.state) }, onClick = onClick)
}

@Composable internal fun DeployStatePill(state: DeployState) {
    val (label, tone) = when (state) {
        DeployState.QUEUED -> R.string.project_queued to Tone.Warning
        DeployState.BUILDING -> R.string.project_building to Tone.Warning
        DeployState.DEPLOYING -> R.string.project_deploying to Tone.Warning
        DeployState.READY -> R.string.project_ready to Tone.Success
        DeployState.FAILED -> R.string.project_failed to Tone.Danger
        DeployState.CANCELLED -> R.string.project_cancelled to Tone.Neutral
        DeployState.UNKNOWN -> R.string.ui_unknown_status to Tone.Neutral
    }
    StatusPill(stringResource(label), tone)
}

@Composable private fun stageName(stage: String?): String? = when (stage) {
    null -> null
    "QUEUED" -> stringResource(R.string.project_queued)
    "BUILDING" -> stringResource(R.string.project_building)
    "INITIALIZING" -> stringResource(R.string.project_starting)
    else -> null
}

/** Where the preview started from this app stands. */
@Composable internal fun PreviewBanner(run: ProjectRun) {
    val open = rememberLinkOpener()
    when (val state = run.preview) {
        PreviewProgress.Idle -> Unit
        is PreviewProgress.Running -> {
            val text = stringResource(R.string.project_deploying_preview)
            Banner(stageName(state.stage)?.let { "$text · $it" } ?: text, Tone.Info, icon = Icons.Rounded.RocketLaunch)
        }
        is PreviewProgress.Ready -> DismissableBanner(stringResource(R.string.project_preview_ready), Tone.Success, run::dismissPreview,
            state.url?.let { url -> stringResource(R.string.project_open) to { open(url); Unit } })
        is PreviewProgress.Failed -> DismissableBanner(
            listOf(stringResource(R.string.project_preview_failed), state.message).filter { it.isNotBlank() }.joinToString("\n"),
            Tone.Danger, run::dismissPreview)
    }
}

@Composable internal fun ReleaseBanner(run: ProjectRun, details: () -> Unit) {
    val release = run.release ?: return
    val label = stringResource(R.string.project_details)
    when {
        release.active -> Banner(stringResource(R.string.project_releasing_production), Tone.Info, icon = Icons.Rounded.Publish, action = label, onAction = details)
        release.succeeded -> DismissableBanner(stringResource(R.string.project_release_finished), Tone.Success, run::clear, label to details)
        else -> DismissableBanner(stringResource(R.string.project_release_failed), Tone.Danger, run::clear, label to details)
    }
}

@Composable private fun DismissableBanner(text: String, tone: Tone, dismiss: () -> Unit, action: Pair<String, () -> Unit>? = null) {
    val colors = tone.colors()
    Surface(shape = MaterialTheme.shapes.small, color = colors.container, contentColor = colors.content) {
        Row(Modifier.fillMaxWidth().padding(start = Space.m), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Icon(if (tone == Tone.Success) Icons.Rounded.CheckCircleOutline else Icons.Rounded.ErrorOutline, null, Modifier.size(20.dp))
            Text(text, Modifier.weight(1f).padding(vertical = Space.s), style = MaterialTheme.typography.bodyMedium, maxLines = 5, overflow = TextOverflow.Ellipsis)
            if (action != null) TextButton(action.second) { Text(action.first, color = colors.content, style = MaterialTheme.typography.labelLarge) }
            IconAction(Icons.Rounded.Close, stringResource(R.string.project_dismiss), tint = colors.content, onClick = dismiss)
        }
    }
}

/** One deployment with its build output, which keeps arriving while it builds. */
@Composable private fun DeploymentSheet(admin: ProjectAdmin, deployment: Deployment, refresh: () -> Unit, close: () -> Unit) {
    val open = rememberLinkOpener()
    val copy = rememberCopier()
    var lines by remember(deployment.id) { mutableStateOf<List<String>?>(null) }
    var seconds by remember(deployment.id) { mutableStateOf<Int?>(null) }
    var error by remember(deployment.id) { mutableStateOf<Msg?>(null) }
    var attempt by remember { mutableIntStateOf(0) }
    var query by remember { mutableStateOf("") }
    val list = rememberLazyListState()

    LaunchedEffect(deployment.id, deployment.state.inProgress, attempt) {
        val vercelId = deployment.vercelId
        if (vercelId == null) { lines = emptyList(); return@LaunchedEffect }
        while (true) {
            try {
                val log = admin.log(vercelId)
                lines = if (log.text.isBlank()) emptyList() else log.text.trimEnd().lines()
                seconds = log.durationSeconds
                error = null
            } catch (e: Exception) { error = message(e) }
            if (!deployment.state.inProgress) break
            delay(6_000)
            refresh()
        }
    }
    val all = lines.orEmpty()
    val visible = if (query.isBlank()) all else all.filter { it.contains(query.trim(), ignoreCase = true) }
    // Follow a running build.
    LaunchedEffect(all.size) { if (deployment.state.inProgress && query.isBlank() && all.isNotEmpty()) list.scrollToItem(all.lastIndex) }

    Sheet(deployment.title ?: stringResource(R.string.project_build_log), close) {
        Column(Modifier.fillMaxHeight(0.92f).padding(horizontal = Space.l), verticalArrangement = Arrangement.spacedBy(Space.s)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                DeployStatePill(deployment.state)
                val facts = listOfNotNull(
                    stringResource(if (deployment.production) R.string.project_production else R.string.project_preview),
                    deployment.shortSha, (seconds ?: deployment.durationSeconds)?.takeIf { it > 0 }?.let { duration(it) })
                Text(facts.joinToString(" · "), Modifier.weight(1f), style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis)
                val openLabel = stringResource(R.string.project_open_browser)
                val linkLabel = stringResource(R.string.project_copy_link)
                val shaLabel = stringResource(R.string.project_copy_sha)
                val logLabel = stringResource(R.string.project_copy_log)
                OverflowMenu(buildList {
                    deployment.url?.let { url ->
                        add(MenuItem(openLabel, Icons.Rounded.OpenInBrowser) { open(url) })
                        add(MenuItem(linkLabel, Icons.Rounded.Link) { copy(url, false) })
                    }
                    deployment.sha?.let { sha -> add(MenuItem(shaLabel, Icons.Rounded.Tag) { copy(sha, false) }) }
                    add(MenuItem(logLabel, Icons.Outlined.ContentCopy, enabled = all.isNotEmpty()) { copy(all.joinToString("\n"), false) })
                }, label = stringResource(R.string.project_log_actions))
            }
            deployment.error?.takeIf { deployment.state == DeployState.FAILED }?.let { Banner(it, Tone.Danger) }
            error?.let { Banner(it.string(), Tone.Danger, action = stringResource(R.string.ui_retry)) { attempt++ } }
            when {
                lines == null && error == null -> Progress()
                lines == null -> Unit
                all.isEmpty() -> EmptyState(Icons.Rounded.Notes, stringResource(R.string.project_no_log),
                    stringResource(if (deployment.state.inProgress) R.string.project_log_starting else R.string.project_log_empty))
                else -> {
                    SearchField(query, { query = it }, stringResource(R.string.project_search_log))
                    Text(if (query.isBlank()) pluralStringResource(R.plurals.project_lines, all.size, all.size)
                        else pluralStringResource(R.plurals.project_matching_lines, visible.size, visible.size),
                        Modifier.padding(horizontal = Space.xs), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Box(Modifier.weight(1f).fillMaxWidth().padding(bottom = Space.l).clip(RoundedCornerShape(12.dp))) {
                        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.surfaceContainerLowest) {
                            LeftToRight { SelectionContainer {
                                LazyColumn(Modifier.fillMaxSize(), state = list, contentPadding = PaddingValues(Space.m)) {
                                    itemsIndexed(visible) { _, line ->
                                        val lowered = line.lowercase()
                                        Text(line.ifEmpty { " " }, fontFamily = androidx.compose.ui.text.font.FontFamily.Monospace, fontSize = 12.sp, lineHeight = 17.sp, color = when {
                                            "error" in lowered || "failed" in lowered -> MaterialTheme.colorScheme.error
                                            "warn" in lowered -> Tone.Warning.colors().content
                                            else -> MaterialTheme.colorScheme.onSurface
                                        })
                                    }
                                }
                            } }
                        }
                    }
                }
            }
        }
    }
}
