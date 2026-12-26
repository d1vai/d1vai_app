package ai.d1v.android.ui

import ai.d1v.android.R
import ai.d1v.android.data.ApiFailure
import ai.d1v.android.data.GitHubRepo
import ai.d1v.android.data.GitHubStatus
import ai.d1v.android.data.Installation
import ai.d1v.android.data.ProjectsCatalog
import ai.d1v.android.data.ProjectsWire
import ai.d1v.android.data.RepoPage
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.FolderCopy
import androidx.compose.material.icons.outlined.Link
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.launch

/** Outlives the screen: the first pull of an imported repository is not waited for. */
private val pulls by lazy { MainScope() }

@Stable internal class GitHubImport(private val catalog: ProjectsCatalog, private val scope: CoroutineScope) {
    var busy by mutableStateOf(false); private set
    var error by mutableStateOf<ErrorText?>(null)
    var limit by mutableStateOf<Boolean?>(null)
    var imported by mutableStateOf<Pair<String, String>?>(null); private set

    fun start(installation: Long, repo: GitHubRepo, name: String, organization: String?) {
        if (busy || imported != null || name.isBlank()) return
        busy = true
        error = null
        scope.launch {
            try {
                val project = catalog.importRepository(installation, repo, name, organization)
                pulls.launch { optional { catalog.pull(project.id) } }
                imported = project.id to project.name.takeUnless { it == project.id }.orEmpty().ifEmpty { name.trim() }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                val api = e as? ApiFailure
                val existing = api?.let(ProjectsWire::existingProject)
                when {
                    existing != null -> imported = existing to name.trim()
                    api?.code == 40301 || api?.code == 40302 -> limit = api.code == 40302
                    else -> error = errorText(e)
                }
            } finally {
                busy = false
            }
        }
    }
}

private data class GitHubData(val status: GitHubStatus, val installations: List<Installation>)

@Composable internal fun GitHubImportScreen(organization: String?) {
    val shell = LocalShell.current
    val entry = LocalEntry.current
    val here = rememberCoroutineScope()
    val catalog = remember(shell.api) { ProjectsCatalog(shell.api) }
    val importer = remember(entry) {
        entry?.kept?.getOrPut("projects.import") { GitHubImport(catalog, entry.scope) } as GitHubImport?
            ?: GitHubImport(catalog, here)
    }
    val data = rememberLoadable("status") {
        val status = catalog.githubStatus()
        GitHubData(status, if (status.configured && status.usable) catalog.installations() else emptyList())
    }
    var chosen by rememberSaveable { mutableStateOf<Long?>(null) }
    var sheet by remember { mutableStateOf<GitHubRepo?>(null) }
    // Coming back from the account's GitHub screen reads the connection again.
    var sentAway by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(Unit) { if (sentAway) { sentAway = false; data.reload() } }
    fun manage() { sentAway = true; shell.nav.push("account/github") }
    LaunchedEffect(importer.imported) {
        importer.imported?.let { (id, name) ->
            shell.nav.changed()
            shell.nav.replace(Route("chat", id, name))
        }
    }
    androidx.activity.compose.BackHandler(importer.busy) {}

    Page(stringResource(R.string.projects_import_github), { if (!importer.busy) shell.nav.pop() }, data.value?.status?.login) {
        Refreshable(data) { value ->
            val installation = value.installations.firstOrNull { it.id == chosen } ?: value.installations.firstOrNull()
            when {
                !value.status.configured -> Scrolling {
                    EmptyState(Icons.Rounded.LinkOff, stringResource(R.string.projects_github_unavailable),
                        stringResource(R.string.projects_github_unavailable_message))
                }
                !value.status.usable -> Scrolling {
                    EmptyState(Icons.Outlined.Link,
                        stringResource(if (value.status.connected) R.string.projects_github_reconnect_title else R.string.projects_github_connect_title),
                        stringResource(R.string.projects_github_connect_message),
                        action = stringResource(if (value.status.connected) R.string.projects_github_reconnect else R.string.projects_github_connect),
                        onAction = ::manage)
                }
                installation == null -> Scrolling {
                    EmptyState(Icons.Outlined.FolderCopy, stringResource(R.string.projects_github_no_access_title),
                        stringResource(R.string.projects_github_no_access_message),
                        action = stringResource(R.string.projects_github_manage), onAction = ::manage)
                }
                else -> Repositories(catalog, installation, value.installations, { chosen = it }) { importer.error = null; sheet = it }
            }
        }
    }
    val installation = data.value?.installations?.let { list -> list.firstOrNull { it.id == chosen } ?: list.firstOrNull() }
    val repo = sheet
    if (repo != null && installation != null) Sheet(stringResource(R.string.projects_import_title), { sheet = null }, dismissible = !importer.busy) {
        ImportSheet(repo, importer.busy, importer.error) { name -> importer.start(installation.id, repo, name, organization) }
    }
    importer.limit?.let { hours ->
        sheet = null
        PlanLimitSheet(hours, close = { importer.limit = null }) { importer.limit = null; shell.nav.push("account/pricing") }
    }
}

@Composable private fun Scrolling(content: @Composable ColumnScope.() -> Unit) {
    LazyColumn(Modifier.fillMaxSize()) { item { Column(content = content) } }
}

@Composable internal fun ImportSheet(repo: GitHubRepo, busy: Boolean, error: ErrorText?, start: (String) -> Unit) {
    var name by rememberSaveable(repo.id) { mutableStateOf(repo.name) }
    Column(Modifier.padding(horizontal = Space.xl).padding(bottom = Space.xl), verticalArrangement = Arrangement.spacedBy(Space.m)) {
        Text(repo.fullName, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Field(name, { name = it }, stringResource(R.string.projects_name), enabled = !busy)
        if (error != null) Banner(error.text(), Tone.Danger)
        if (busy) {
            Text(stringResource(R.string.projects_importing), style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        PrimaryButton(stringResource(R.string.projects_import), enabled = name.isNotBlank(), busy = busy) { start(name) }
    }
}

@Composable private fun Repositories(
    catalog: ProjectsCatalog, installation: Installation, installations: List<Installation>,
    choose: (Long) -> Unit, pick: (GitHubRepo) -> Unit,
) {
    var query by rememberSaveable { mutableStateOf("") }
    var pages by rememberSaveable(installation.id) { mutableIntStateOf(1) }
    val data = rememberLoadable(installation.id, pages) {
        var result: RepoPage = catalog.repositories(installation.id)
        var all = result.items
        for (page in 2..minOf(pages, result.totalPages)) {
            result = catalog.repositories(installation.id, page)
            all = all + result.items
        }
        RepoPage(all.distinctBy { it.id }, result.page, result.totalPages)
    }
    Readable(Modifier.fillMaxSize()) {
        Column(Modifier.fillMaxSize()) {
            if (installations.size > 1) Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = Space.l),
                horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                installations.forEach {
                    FilterChip(it.id == installation.id, { choose(it.id) }, { Text(it.account) }, shape = MaterialTheme.shapes.large, border = null,
                        colors = FilterChipDefaults.filterChipColors(containerColor = MaterialTheme.colorScheme.surfaceContainer))
                }
            }
            SearchField(query, { query = it }, stringResource(R.string.projects_search_repos),
                Modifier.padding(horizontal = Space.l, vertical = Space.s))
            val value = data.value
            when {
                value == null && data.loading -> SkeletonRows()
                value == null -> FailedState(data.error, data::reload)
                else -> {
                    val shown = value.items.filter { repo ->
                        query.isBlank() || listOf(repo.fullName, repo.description, repo.language).any { it.contains(query.trim(), true) }
                    }
                    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(Space.l, Space.xs, Space.l, Space.xxl)) {
                        if (value.items.isEmpty()) item {
                            EmptyState(Icons.Outlined.FolderCopy, stringResource(R.string.projects_github_no_repos))
                        } else if (shown.isEmpty()) item {
                            EmptyState(Icons.Rounded.SearchOff, stringResource(R.string.projects_github_no_match))
                        }
                        itemsIndexed(shown, key = { _, r -> r.id }) { i, repo ->
                            androidx.compose.material3.Surface(shape = groupShape(i, shown.size), color = MaterialTheme.colorScheme.surfaceContainerLowest) {
                                Column {
                                    if (i > 0) RowDivider(IconRowInset)
                                    ListRow(repo.name,
                                        subtitle = listOf(repo.language, repo.description).filter { it.isNotBlank() }.joinToString(" · ").ifEmpty { repo.fullName },
                                        icon = if (repo.isPrivate) Icons.Rounded.Lock else Icons.Rounded.Public,
                                        iconTint = MaterialTheme.colorScheme.onSurfaceVariant, subtitleLines = 1) { pick(repo) }
                                }
                            }
                        }
                        if (value.page < value.totalPages) item {
                            Box(Modifier.fillMaxWidth().padding(top = Space.m), contentAlignment = Alignment.Center) {
                                SmallButton(stringResource(R.string.projects_load_more), busy = data.loading) { pages++ }
                            }
                        }
                    }
                }
            }
        }
    }
}
