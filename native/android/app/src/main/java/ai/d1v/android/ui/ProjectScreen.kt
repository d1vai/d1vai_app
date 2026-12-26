package ai.d1v.android.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Chat
import androidx.compose.material.icons.outlined.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import ai.d1v.android.R
import ai.d1v.android.data.Deployment
import ai.d1v.android.data.EnvScope
import ai.d1v.android.data.ProjectInfo
import ai.d1v.android.data.ProjectState
import ai.d1v.android.data.hostOf

/** Routes: project(id, name), project/deployments(id), project/domains(id), project/env(id), project/settings(id). */
@Composable internal fun ProjectRoutes(route: Route) {
    val id = route.arg(0)
    when (route.name) {
        "project/deployments" -> ProjectDeploymentsScreen(id)
        "project/domains" -> ProjectDomainsScreen(id)
        "project/env" -> ProjectEnvScreen(id)
        "project/settings" -> ProjectSettingsScreen(id)
        else -> ProjectOverviewScreen(id, route.arg(1))
    }
}

/** The small values on the right of the overview's rows. Each is read on its own and may stay empty. */
private data class Counts(val domains: Int? = null, val variables: Int? = null, val storage: Boolean? = null)

@Composable private fun ProjectOverviewScreen(id: String, routeName: String) {
    val nav = LocalShell.current.nav
    val shell = LocalShell.current
    val context = LocalContext.current
    val open = rememberLinkOpener()
    val admin = rememberAdmin(id)
    val run = rememberProjectRun(id)
    val project = rememberLoadable(id, "overview") { admin.project() }
    val deployments = rememberLoadable(id, "latest") { admin.deployments() }
    val domains = rememberLoadable(id, "domain-count") { admin.domains().domains.size }
    val variables = rememberLoadable(id, "env-count") { admin.variables(EnvScope.DEV).size + admin.variables(EnvScope.PROD).size }
    val storage = rememberLoadable(id, "storage") { admin.storageReady() }
    OnRunChange(run) { project.reload(); deployments.reload(); domains.reload() }
    var release by remember { mutableStateOf(false) }
    val scroll = rememberScrollState()

    val value = project.value
    val name = value?.name?.ifEmpty { null } ?: routeName.ifEmpty { stringResource(R.string.ui_project) }
    val edit = stringResource(R.string.project_edit_details)
    val share = stringResource(R.string.project_share_link)
    val web = stringResource(R.string.project_open_web)
    Page(if (scroll.value > 140) name else "", { nav.pop() }, actions = {
        if (value != null) OverflowMenu(buildList {
            add(MenuItem(edit, Icons.Outlined.Edit) { nav.push("project/settings", id) })
            (value.productionUrl ?: value.previewUrl)?.let { url -> add(MenuItem(share, Icons.Rounded.Share) { shareText(context, url) }) }
            add(MenuItem(web, Icons.Outlined.Public) { shell.openWeb("https://www.d1v.ai/project/${android.net.Uri.encode(id)}") })
        })
    }) {
        Refreshable(project, skeleton = { SkeletonRows(4) }) { p ->
            val refresh = {
                deployments.reload(); domains.reload(); variables.reload(); storage.reload()
            }
            // A pull reads everything on the page again, not only the project.
            var wasLoading by remember { mutableStateOf(false) }
            LaunchedEffect(project.loading) { if (project.loading) wasLoading = true else if (wasLoading) { wasLoading = false; refresh() } }
            Column(Modifier.fillMaxSize().verticalScroll(scroll)) {
                Readable {
                    Column(Modifier.fillMaxWidth().padding(horizontal = Space.l).padding(bottom = Space.xl),
                        verticalArrangement = Arrangement.spacedBy(Space.m)) {
                        Header(p, name)
                        PrimaryButton(stringResource(R.string.project_open_chat), icon = Icons.AutoMirrored.Rounded.Chat) { nav.push("chat", id, p.name) }
                        Row(Modifier.height(IntrinsicSize.Min), horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                            Tile(stringResource(R.string.project_deploy_preview), Icons.Rounded.RocketLaunch, run.previewRunning) { run.deployPreview() }
                            Tile(stringResource(R.string.project_release), Icons.Rounded.Publish, run.releasing) { release = true }
                            Tile(stringResource(R.string.project_open_preview), Icons.Outlined.Public, false, enabled = p.previewUrl != null) { p.previewUrl?.let { open(it) } }
                        }
                        PreviewBanner(run)
                        ReleaseBanner(run) { release = true }
                        Addresses(p)
                        SectionLabel(stringResource(R.string.project_latest_deployment))
                        LatestDeployment(deployments) { nav.push("project/deployments", id) }
                        SectionLabel(stringResource(R.string.project_code))
                        Card {
                            ListRow(stringResource(R.string.ui_files), icon = Icons.Outlined.Folder) { nav.push("files", id, p.name) }
                            RowDivider(IconRowInset)
                            ListRow(stringResource(R.string.project_repository), subtitle = p.repository, icon = Icons.Rounded.AccountTree, value = p.branch, subtitleLines = 1) { nav.push("data/repository", id) }
                            RowDivider(IconRowInset)
                            ListRow(stringResource(R.string.ui_terminal), icon = Icons.Rounded.Terminal) { nav.push("terminal", id, p.name) }
                        }
                        SectionLabel(stringResource(R.string.project_manage))
                        Card {
                            ListRow(stringResource(R.string.ui_deployments), icon = Icons.Rounded.RocketLaunch,
                                value = deployments.value?.size?.takeIf { it > 0 }?.toString()) { nav.push("project/deployments", id) }
                            RowDivider(IconRowInset)
                            ListRow(stringResource(R.string.ui_domains), icon = Icons.Rounded.Language,
                                value = domains.value?.takeIf { it > 0 }?.toString()) { nav.push("project/domains", id) }
                            RowDivider(IconRowInset)
                            ListRow(stringResource(R.string.project_env), icon = Icons.Rounded.Key,
                                value = variables.value?.takeIf { it > 0 }?.toString()) { nav.push("project/env", id) }
                        }
                        Card {
                            Integration(stringResource(R.string.project_database), Icons.Outlined.Storage, p.hasDatabase) { nav.push("data/database", id) }
                            RowDivider(IconRowInset)
                            Integration(stringResource(R.string.ui_payments), Icons.Outlined.CreditCard, p.hasPayments) { nav.push("data/payments", id) }
                            RowDivider(IconRowInset)
                            Integration(stringResource(R.string.ui_analytics), Icons.Rounded.BarChart, p.hasAnalytics) { nav.push("data/analytics", id) }
                            RowDivider(IconRowInset)
                            Integration(stringResource(R.string.ui_storage), Icons.Outlined.Inventory2, storage.value) { nav.push("data/storage", id) }
                        }
                        SectionLabel(stringResource(R.string.project_details))
                        Card {
                            p.createdAt?.let {
                                ListRow(stringResource(R.string.project_created), value = mediumDate(it))
                                RowDivider()
                            }
                            val copy = rememberCopier()
                            ListRow(stringResource(R.string.project_id), subtitle = p.id, subtitleLines = 1,
                                trailing = { Icon(Icons.Outlined.ContentCopy, stringResource(R.string.ui_copy), Modifier.size(20.dp), tint = MaterialTheme.colorScheme.primary) }) { copy(p.id, false) }
                            RowDivider()
                            ListRow(stringResource(R.string.project_settings)) { nav.push("project/settings", id) }
                        }
                    }
                }
            }
        }
    }
    if (release) ReleaseSheet(run, id, value?.name ?: name, value?.productionUrl) { release = false }
    HoursLimit(run)
}

@Composable private fun Header(p: ProjectInfo, name: String) {
    Row(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}, horizontalArrangement = Arrangement.spacedBy(Space.l)) {
        EmojiAvatar(p.emoji, 64.dp)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(Space.xs)) {
            Text(name, Modifier.semantics { heading() }, style = MaterialTheme.typography.headlineSmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
            (p.productionUrl ?: p.previewUrl)?.let {
                Text(hostOf(it), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.primary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            if (p.summary.isNotBlank()) Text(p.summary, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 4, overflow = TextOverflow.Ellipsis)
            Row(Modifier.padding(top = 2.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                ProjectStatePill(p.state)
                relativeTime(p.updatedAt)?.let {
                    Text(stringResource(R.string.project_updated, it), style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
    }
}

@Composable private fun ProjectStatePill(state: ProjectState) {
    val (label, tone, icon) = when (state) {
        ProjectState.LIVE -> Triple(R.string.project_state_live, Tone.Success, Icons.Rounded.Language)
        ProjectState.PREVIEW -> Triple(R.string.project_preview, Tone.Info, Icons.Outlined.Visibility)
        ProjectState.DRAFT -> Triple(R.string.project_state_draft, Tone.Neutral, Icons.Outlined.Edit)
        ProjectState.SETTING_UP -> Triple(R.string.project_state_setting_up, Tone.Warning, Icons.Rounded.HourglassEmpty)
        ProjectState.FAILED -> Triple(R.string.project_failed, Tone.Danger, Icons.Rounded.ErrorOutline)
        ProjectState.ARCHIVED -> Triple(R.string.project_state_archived, Tone.Neutral, Icons.Outlined.Archive)
        ProjectState.OTHER -> Triple(R.string.ui_unknown_status, Tone.Neutral, Icons.Outlined.Info)
    }
    StatusPill(stringResource(label), tone, icon)
}

@Composable private fun RowScope.Tile(label: String, icon: ImageVector, busy: Boolean, enabled: Boolean = true, onClick: () -> Unit) {
    val c = MaterialTheme.colorScheme
    val tint = if (enabled) c.primary else c.outline
    Surface(onClick, Modifier.weight(1f).fillMaxHeight().heightIn(min = 72.dp), enabled = enabled && !busy,
        shape = MaterialTheme.shapes.medium, color = c.surfaceContainerLowest) {
        Column(Modifier.padding(horizontal = 6.dp, vertical = Space.m), horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterVertically)) {
            Box(Modifier.size(24.dp), contentAlignment = Alignment.Center) {
                if (busy) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp) else Icon(icon, null, Modifier.size(22.dp), tint = tint)
            }
            Text(label, style = MaterialTheme.typography.labelMedium, color = tint, textAlign = TextAlign.Center, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable private fun Addresses(p: ProjectInfo) {
    SectionLabel(stringResource(R.string.project_addresses))
    Card {
        if (p.previewUrl == null && p.productionUrl == null) {
            ListRow(stringResource(R.string.project_not_deployed), icon = Icons.Rounded.AddLink, iconTint = MaterialTheme.colorScheme.outline,
                subtitle = stringResource(R.string.project_not_deployed_hint), subtitleLines = 3)
        }
        p.previewUrl?.let { LinkRow(stringResource(R.string.project_preview), it, Icons.Outlined.Visibility) }
        if (p.previewUrl != null && p.productionUrl != null) RowDivider(IconRowInset)
        p.productionUrl?.let { LinkRow(stringResource(R.string.project_production), it, Icons.Rounded.Language) }
    }
}

/** A web address: tap opens it, the menu copies and shares. */
@Composable internal fun LinkRow(title: String, url: String, icon: ImageVector) {
    val open = rememberLinkOpener()
    val copy = rememberCopier()
    val context = LocalContext.current
    val openLabel = stringResource(R.string.project_open_browser)
    val copyLabel = stringResource(R.string.project_copy_link)
    val shareLabel = stringResource(R.string.project_share_link)
    ListRow(title, subtitle = hostOf(url), icon = icon, subtitleLines = 1, trailing = {
        Box(Modifier.offset(x = Space.m)) {
            OverflowMenu(listOf(
                MenuItem(openLabel, Icons.Rounded.OpenInBrowser) { open(url) },
                MenuItem(copyLabel, Icons.Outlined.ContentCopy) { copy(url, false) },
                MenuItem(shareLabel, Icons.Rounded.Share) { shareText(context, url) },
            ), label = stringResource(R.string.project_link_actions))
        }
    }) { open(url) }
}

@Composable private fun LatestDeployment(data: Loadable<List<Deployment>>, open: () -> Unit) {
    Card {
        val list = data.value
        val latest = list?.firstOrNull()
        when {
            latest != null -> DeploymentRow(latest, onClick = open)
            list != null -> ListRow(stringResource(R.string.project_no_deployments_row), icon = Icons.Rounded.RocketLaunch,
                iconTint = MaterialTheme.colorScheme.outline, onClick = open)
            data.loading -> Column(Modifier.padding(Space.l), verticalArrangement = Arrangement.spacedBy(Space.s)) {
                Skeleton(Modifier.fillMaxWidth(0.7f).height(14.dp)); Skeleton(Modifier.fillMaxWidth(0.45f).height(11.dp))
            }
            else -> ListRow(stringResource(R.string.project_deployments_failed), icon = Icons.Rounded.ErrorOutline,
                iconTint = MaterialTheme.colorScheme.outline, onClick = open)
        }
    }
}

@Composable private fun Integration(title: String, icon: ImageVector, on: Boolean?, open: () -> Unit) {
    ListRow(title, icon = icon, trailing = {
        if (on != null) StatusPill(stringResource(if (on) R.string.project_on else R.string.project_not_set_up),
            if (on) Tone.Success else Tone.Neutral, if (on) Icons.Rounded.Check else null)
        Chevron()
    }, onClick = open)
}
