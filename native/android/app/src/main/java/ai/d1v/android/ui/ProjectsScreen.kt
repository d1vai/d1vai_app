package ai.d1v.android.ui

import ai.d1v.android.R
import ai.d1v.android.data.Organization
import ai.d1v.android.data.PlanSummary
import ai.d1v.android.data.ProjectItem
import ai.d1v.android.data.ProjectState
import ai.d1v.android.data.ProjectsCatalog
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Layers
import androidx.compose.material.icons.outlined.Schedule
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch

/** Routes: projects, projects/new, projects/templates, projects/github */
@Composable internal fun ProjectsRoutes(route: Route) {
    when (route.name) {
        "projects/new" -> NewProjectScreen(route.arg(0))
        "projects/templates" -> TemplatesScreen()
        "projects/github" -> GitHubImportScreen(route.arg(0).ifEmpty { null })
        else -> ProjectList()
    }
}

internal data class ProjectsData(val projects: List<ProjectItem>, val plan: PlanSummary?, val organizations: List<Organization>)

@Composable private fun ProjectList() {
    val shell = LocalShell.current
    val catalog = remember(shell.api) { ProjectsCatalog(shell.api) }
    val data = rememberLoadable(shell.organizationId) {
        coroutineScope {
            // The plan card and the workspace switch are extras: the list shows without them.
            val plan = async { optional { catalog.plan() } }
            val organizations = async { optional { catalog.organizations() }.orEmpty() }
            val projects = catalog.projects(shell.organizationId)
            ProjectsData(projects, plan.await(), organizations.await())
        }
    }
    var query by rememberSaveable { mutableStateOf("") }
    var archivedOpen by rememberSaveable { mutableStateOf(false) }
    var deleting by remember { mutableStateOf<ProjectItem?>(null) }
    var busy by remember { mutableStateOf(false) }
    var deleteError by remember { mutableStateOf<ErrorText?>(null) }
    var limit by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val deleted = stringResource(R.string.projects_deleted)
    val create = {
        if (data.value?.plan?.canCreateProject == false) limit = true else shell.nav.push("projects/new")
    }

    Column(Modifier.fillMaxSize()) {
        Readable {
            Column {
                LargeTitle(stringResource(R.string.ui_projects)) {
                    val organizations = data.value?.organizations.orEmpty()
                    if (organizations.isNotEmpty()) OrganizationChip(organizations, shell.organizationId, shell.selectOrganization)
                    IconAction(Icons.Rounded.Add, stringResource(R.string.ui_new_project), tint = MaterialTheme.colorScheme.primary, onClick = create)
                }
                if (!data.value?.projects.isNullOrEmpty()) SearchField(query, { query = it }, stringResource(R.string.ui_search),
                    Modifier.padding(horizontal = Space.l).padding(bottom = Space.s))
            }
        }
        Refreshable(data) { value ->
            val shown = value.projects.filter { it.matches(query) }
            val current = shown.filter { it.state != ProjectState.Archived }
            val archived = shown.filter { it.state == ProjectState.Archived }
            val searching = query.isNotBlank()
            Readable(Modifier.fillMaxSize()) {
                LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(start = Space.l, end = Space.l, top = Space.xs, bottom = Space.xl)) {
                    deleteError?.let { item("error") { Banner(it.text(), Tone.Danger, Modifier.padding(bottom = Space.m)) } }
                    if (value.plan != null && !searching) item("plan") {
                        PlanUsageCard(value.plan) { shell.nav.push("account/plan") }
                    }
                    if (value.projects.isEmpty()) item("empty") {
                        EmptyState(Icons.Outlined.Layers, stringResource(R.string.projects_empty_title), stringResource(R.string.projects_empty_message),
                            action = stringResource(R.string.ui_new_project), onAction = create)
                    } else if (shown.isEmpty()) item("none") {
                        EmptyState(Icons.Rounded.SearchOff, stringResource(R.string.ui_no_match), stringResource(R.string.projects_no_match_message, query.trim()))
                    }
                    if (current.isNotEmpty()) item("count") {
                        SectionLabel(pluralCount(current.size), Modifier.padding(top = Space.l, bottom = Space.s))
                    }
                    itemsIndexed(current, key = { _, p -> p.id }) { i, project ->
                        ProjectRow(project, groupShape(i, current.size), divider = i > 0,
                            open = { shell.nav.push("project", project.id, project.name) }, delete = { deleteError = null; deleting = project })
                    }
                    if (archived.isNotEmpty()) item("archived") {
                        ArchivedHeader(archived.size, archivedOpen || searching) { archivedOpen = !archivedOpen }
                    }
                    if (archivedOpen || searching) itemsIndexed(archived, key = { _, p -> p.id }) { i, project ->
                        ProjectRow(project, groupShape(i, archived.size), divider = i > 0,
                            open = { shell.nav.push("project", project.id, project.name) }, delete = { deleteError = null; deleting = project })
                    }
                }
            }
        }
    }
    deleting?.let { project ->
        Confirm(stringResource(R.string.projects_delete_title, project.name),
            stringResource(if (project.deviceDefault) R.string.projects_delete_device else R.string.projects_delete_message),
            stringResource(R.string.projects_delete_action), danger = true, busy = busy, close = { deleting = null }) {
            if (!busy) {
                busy = true
                scope.launch {
                    try {
                        catalog.delete(project.id)
                        data.value = data.value?.let { it.copy(projects = it.projects.filterNot { p -> p.id == project.id }) }
                        shell.say(deleted)
                        data.reload()
                    } catch (e: Exception) {
                        deleteError = errorText(e)
                    } finally {
                        busy = false
                        deleting = null
                    }
                }
            }
        }
    }
    if (limit) PlanLimitSheet(hours = false, close = { limit = false }) { limit = false; shell.nav.push("account/pricing") }
}

@Composable private fun pluralCount(count: Int) = androidx.compose.ui.res.pluralStringResource(R.plurals.projects_count, count, count)

/** Rows of one group look like a single card while the list stays lazy. */
@Composable internal fun groupShape(index: Int, count: Int): Shape {
    val r = 16.dp
    val none = 0.dp
    val top = if (index == 0) r else none
    val bottom = if (index == count - 1) r else none
    return RoundedCornerShape(top, top, bottom, bottom)
}

@OptIn(ExperimentalFoundationApi::class, ExperimentalMaterial3Api::class)
@Composable private fun ProjectRow(project: ProjectItem, shape: Shape, divider: Boolean, open: () -> Unit, delete: () -> Unit) {
    val c = MaterialTheme.colorScheme
    var menu by remember { mutableStateOf(false) }
    val deleteLabel = stringResource(R.string.projects_delete_action)
    // The swipe only asks; the row goes when the server has deleted the project.
    val swipe = rememberSwipeToDismissBoxState(confirmValueChange = { if (it == SwipeToDismissBoxValue.EndToStart) delete(); false },
        positionalThreshold = { it * 0.4f })
    SwipeToDismissBox(swipe, enableDismissFromStartToEnd = false, modifier = Modifier.clip(shape), backgroundContent = {
        if (swipe.dismissDirection == SwipeToDismissBoxValue.EndToStart) Box(Modifier.fillMaxSize().background(c.error).padding(end = Space.xl),
            contentAlignment = Alignment.CenterEnd) { Icon(Icons.Rounded.Delete, null, tint = c.onError) }
    }) {
        Column(Modifier.background(c.surfaceContainerLowest)) {
            if (divider) RowDivider(70.dp)
            Box {
                Row(Modifier.fillMaxWidth()
                    .combinedClickable(role = Role.Button, onLongClickLabel = deleteLabel, onLongClick = { menu = true }, onClick = open)
                    .semantics(mergeDescendants = true) { customActions = listOf(CustomAccessibilityAction(deleteLabel) { delete(); true }) }
                    .padding(start = Space.l, end = Space.m, top = Space.m, bottom = Space.m),
                    horizontalArrangement = Arrangement.spacedBy(Space.m)) {
                    EmojiAvatar(project.emoji)
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(project.name, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        if (project.summary.isNotEmpty()) Text(project.summary, style = MaterialTheme.typography.bodyMedium,
                            color = c.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Row(Modifier.padding(top = 4.dp), verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                            ProjectStatePill(project)
                            project.updatedAt?.let {
                                Text(updatedText(it), style = MaterialTheme.typography.labelMedium, color = c.onSurfaceVariant,
                                    maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                        }
                    }
                    Box(Modifier.align(Alignment.CenterVertically)) { Chevron() }
                }
                DropdownMenu(menu, { menu = false }, containerColor = c.surfaceContainerLowest) {
                    DropdownMenuItem({ Text(deleteLabel, color = c.error) }, { menu = false; delete() },
                        leadingIcon = { Icon(Icons.Rounded.Delete, null, tint = c.error) })
                }
            }
        }
    }
}

@Composable private fun ProjectStatePill(project: ProjectItem) {
    val (label, tone, icon) = when (project.state) {
        ProjectState.Live -> Triple(R.string.projects_state_live, Tone.Success, Icons.Rounded.Language)
        ProjectState.Preview -> Triple(R.string.projects_state_preview, Tone.Info, Icons.Rounded.Visibility)
        ProjectState.Draft -> Triple(R.string.projects_state_draft, Tone.Neutral, Icons.Rounded.Edit)
        ProjectState.SettingUp -> Triple(R.string.projects_state_setting_up, Tone.Warning, Icons.Rounded.HourglassEmpty)
        ProjectState.Failed -> Triple(R.string.projects_state_failed, Tone.Danger, Icons.Rounded.ErrorOutline)
        ProjectState.Archived -> Triple(R.string.projects_state_archived, Tone.Neutral, Icons.Rounded.Inventory2)
        ProjectState.Other -> Triple(R.string.ui_unknown_status, Tone.Neutral, Icons.Rounded.Info)
    }
    StatusPill(stringResource(label), tone, icon)
}

@Composable private fun ArchivedHeader(count: Int, open: Boolean, toggle: () -> Unit) {
    val c = MaterialTheme.colorScheme
    Row(Modifier.padding(top = Space.m, bottom = Space.xs).clip(CircleShape).clickable(role = Role.Button, onClick = toggle)
        .heightIn(min = 48.dp).padding(horizontal = Space.xs), verticalAlignment = Alignment.CenterVertically) {
        Text(stringResource(R.string.projects_archived_count, count), style = MaterialTheme.typography.titleSmall, color = c.onSurfaceVariant)
        Icon(if (open) Icons.Rounded.ExpandLess else Icons.Rounded.ExpandMore, null, Modifier.padding(start = Space.xs).size(20.dp), tint = c.onSurfaceVariant)
    }
}

@Composable internal fun OrganizationChip(organizations: List<Organization>, selected: String?, select: (String?) -> Unit,
    modifier: Modifier = Modifier) {
    val c = MaterialTheme.colorScheme
    var open by remember { mutableStateOf(false) }
    val name = organizations.firstOrNull { it.id == selected }?.name ?: stringResource(R.string.projects_personal)
    val label = stringResource(R.string.ui_organization)
    Box(modifier) {
        Row(Modifier.clip(CircleShape).clickable(onClickLabel = label, role = Role.Button) { open = true }.heightIn(min = 48.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Row(Modifier.background(c.surfaceContainer, CircleShape).heightIn(min = 34.dp).padding(start = 12.dp, end = 6.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Text(name, Modifier.widthIn(max = 108.dp), style = MaterialTheme.typography.labelLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Icon(Icons.Rounded.ArrowDropDown, null, Modifier.size(20.dp), tint = c.onSurfaceVariant)
            }
        }
        DropdownMenu(open, { open = false }, containerColor = c.surfaceContainerLowest) {
            (listOf<Organization?>(null) + organizations).forEach { item ->
                DropdownMenuItem({ Text(item?.name ?: stringResource(R.string.projects_personal)) }, { open = false; select(item?.id) },
                    trailingIcon = if (item?.id == selected) ({ Icon(Icons.Rounded.Check, null, tint = c.primary) }) else null)
            }
        }
    }
}

@Composable private fun PlanUsageCard(plan: PlanSummary, open: () -> Unit) {
    val c = MaterialTheme.colorScheme
    val hours = plan.hoursFraction
    Card(onClick = open) {
        Column(Modifier.padding(Space.l), verticalArrangement = Arrangement.spacedBy(Space.m)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                    Text(stringResource(R.string.projects_plan_title), Modifier.weight(1f, fill = false), style = MaterialTheme.typography.titleMedium,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                    PlanBadge(plan.plan.replaceFirstChar { it.uppercase() }, plan.plan != "free")
                }
                if (plan.plan == "free") Text(stringResource(R.string.projects_upgrade), style = MaterialTheme.typography.labelLarge, color = c.primary)
                Chevron()
            }
            UsageLine(Icons.Outlined.Layers, stringResource(R.string.ui_projects),
                stringResource(R.string.projects_of, plan.projects, plan.maxProjects), plan.projectsFraction)
            UsageLine(Icons.Outlined.Schedule, stringResource(R.string.projects_hours),
                plan.secondsPerMonth?.let { limit ->
                    stringResource(R.string.projects_hours_of, hoursText(minOf(plan.seconds, limit)), hoursText(limit))
                } ?: stringResource(R.string.projects_unlimited), hours)
            val notice = when {
                hours != null && hours >= 1f -> R.string.projects_hours_used_up to Tone.Danger
                plan.projectsFraction >= 1f -> R.string.projects_limit_reached to Tone.Danger
                hours != null && hours >= 0.85f -> R.string.projects_hours_low to Tone.Warning
                else -> null
            }
            if (notice != null) Banner(stringResource(notice.first), notice.second)
        }
    }
}

@Composable private fun UsageLine(icon: ImageVector, label: String, value: String, fraction: Float?) {
    val c = MaterialTheme.colorScheme
    Column(Modifier.semantics(mergeDescendants = true) {}, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(icon, null, Modifier.size(16.dp), tint = c.onSurfaceVariant)
            Text(label, Modifier.weight(1f).padding(horizontal = 6.dp), style = MaterialTheme.typography.bodyMedium, color = c.onSurfaceVariant,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(value, style = MaterialTheme.typography.bodyMedium, maxLines = 1)
        }
        if (fraction != null) UsageBar(fraction)
    }
}

/** The upgrade prompt for a plan limit. The server's message is English only, so the app has its own. */
@Composable internal fun PlanLimitSheet(hours: Boolean, close: () -> Unit, plans: () -> Unit) {
    Sheet(stringResource(if (hours) R.string.projects_hours_title else R.string.projects_limit_title), close) {
        PlanLimitContent(hours, close, plans)
    }
}

@Composable internal fun PlanLimitContent(hours: Boolean, close: () -> Unit, plans: () -> Unit) {
    Column(Modifier.padding(horizontal = Space.xl).padding(bottom = Space.xl), verticalArrangement = Arrangement.spacedBy(Space.m)) {
        Text(stringResource(if (hours) R.string.projects_hours_message else R.string.projects_limit_message),
            style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        PrimaryButton(stringResource(R.string.projects_view_plans), Modifier.fillMaxWidth().padding(top = Space.s), onClick = plans)
        TextButton(close, Modifier.fillMaxWidth().heightIn(min = 48.dp)) { Text(stringResource(R.string.projects_not_now)) }
    }
}
