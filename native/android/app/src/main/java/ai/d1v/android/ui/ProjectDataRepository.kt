package ai.d1v.android.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AccountTree
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.OpenInNew
import androidx.compose.material.icons.rounded.UnfoldMore
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ai.d1v.android.R
import ai.d1v.android.data.Commit
import ai.d1v.android.data.CommitDiff
import ai.d1v.android.data.CommitFile
import ai.d1v.android.data.DataProject
import ai.d1v.android.data.DiffKind
import ai.d1v.android.data.DiffLine

@Composable internal fun RepositoryScreen(projectId: String) {
    val github = stringResource(R.string.data_open_github)
    val open = rememberLinkOpener()
    ProjectGate(projectId, stringResource(R.string.data_repository), actions = { project ->
        val name = project.repository
        if (name != null) IconAction(Icons.Rounded.OpenInNew, github) { open("https://github.com/$name") }
    }) { project, _ -> Branches(project) }
}

@Composable private fun ColumnScope.Branches(project: DataProject) {
    val service = rememberProjectData()
    val branches = rememberLoadable(project.id, "branches") { service.branches(project.id) }
    var picked by rememberKept("branch") { mutableStateOf("") }
    var choosing by remember { mutableStateOf(false) }
    val list = branches.value
    if (list == null) {
        if (branches.loading) SkeletonRows() else FailedState(branches.error, branches::reload)
        return
    }
    if (list.isEmpty()) {
        Refreshable(branches) {
            LazyColumn(Modifier.fillMaxSize()) {
                item { EmptyState(Icons.Rounded.AccountTree, stringResource(R.string.data_no_repository), stringResource(R.string.data_no_repository_detail)) }
            }
        }
        return
    }
    val branch = list.firstOrNull { it.name == picked }?.name ?: list.firstOrNull { it.name == project.branch }?.name ?: list.first().name
    val commits = rememberLoadable(project.id, "commits", branch) { service.commits(project.id, branch) }
    Commits(project, branch, commits, onBranch = { choosing = true }) { branches.reload(); commits.reload() }
    if (choosing) Sheet(stringResource(R.string.data_branches), { choosing = false }) {
        LazyColumn(Modifier.padding(horizontal = Space.l), contentPadding = PaddingValues(bottom = Space.xl)) {
            item {
                Card {
                    list.forEachIndexed { i, item ->
                        if (i > 0) RowDivider()
                        ListRow(item.name, subtitle = if (item.protected) stringResource(R.string.data_protected) else null, trailing = {
                            if (item.name == branch) Icon(Icons.Rounded.Check, null, Modifier.size(20.dp), tint = MaterialTheme.colorScheme.primary)
                        }) { picked = item.name; choosing = false }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable private fun Commits(project: DataProject, branch: String, commits: Loadable<List<Commit>>, onBranch: () -> Unit, refresh: () -> Unit) {
    val nav = LocalShell.current.nav
    PullToRefreshBox(isRefreshing = commits.loading && commits.value != null, onRefresh = refresh, modifier = Modifier.fillMaxSize()) {
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(Space.l), verticalArrangement = Arrangement.spacedBy(Space.m)) {
            item {
                Readable {
                    Card {
                        project.repository?.let {
                            ListRow(it.substringAfter('/'), subtitle = it.substringBefore('/', ""), icon = Icons.Rounded.AccountTree)
                            RowDivider(IconRowInset)
                        }
                        ListRow(stringResource(R.string.data_branch), icon = Icons.Rounded.AccountTree.takeIf { project.repository == null },
                            leading = if (project.repository != null) ({ Spacer(Modifier.width(24.dp)) }) else null, value = branch,
                            trailing = { Icon(Icons.Rounded.UnfoldMore, null, Modifier.size(20.dp), tint = MaterialTheme.colorScheme.outline) }, onClick = onBranch)
                    }
                }
            }
            item { Readable { SectionLabel(R.string.data_commits, Modifier.padding(top = Space.xs)) } }
            val value = commits.value
            if (commits.error != 0 && value != null) item {
                Readable { Banner(stringResource(commits.error), Tone.Danger, action = stringResource(R.string.ui_retry), onAction = commits::reload) }
            }
            item {
                Readable {
                    when {
                        value == null && commits.loading -> Column(verticalArrangement = Arrangement.spacedBy(Space.m)) { repeat(4) { Skeleton(Modifier.fillMaxWidth().height(56.dp)) } }
                        value == null -> FailedState(commits.error, commits::reload)
                        else -> Card {
                            if (value.isEmpty()) CardNote(stringResource(R.string.data_no_commits))
                            value.forEachIndexed { i, commit ->
                                if (i > 0) RowDivider()
                                val meta = listOfNotNull(commit.author, relativeTime(commit.date)).joinToString(" · ")
                                CommitRow(commit, meta) { nav.push("data/commit", project.id, commit.sha, commit.author.orEmpty(), commit.date.orEmpty()) }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable private fun CommitRow(commit: Commit, meta: String, open: () -> Unit) {
    val c = MaterialTheme.colorScheme
    Row(Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = open).heightIn(min = 54.dp).padding(horizontal = Space.l, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.m)) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Text(commit.title, style = MaterialTheme.typography.bodyLarge, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Row(horizontalArrangement = Arrangement.spacedBy(Space.s), verticalAlignment = Alignment.CenterVertically) {
                Text(commit.shortSha, style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace), color = c.onSurfaceVariant)
                Text(meta, style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        Chevron()
    }
}

// ---- One commit ----------------------------------------------------------------------------

private const val MaxLines = 400

@Composable internal fun CommitScreen(projectId: String, sha: String, author: String, date: String) {
    val service = rememberProjectData()
    val nav = LocalShell.current.nav
    val copy = rememberCopy()
    val collapsed = rememberKept("collapsed") { mutableStateMapOf<String, Boolean>() }
    val data = rememberLoadable(projectId, sha) { service.commitDiff(projectId, sha) }
    Page(stringResource(R.string.data_commit), { nav.pop() }, sha.take(7), actions = {
        IconAction(Icons.Rounded.ContentCopy, stringResource(R.string.data_copy_hash)) { copy(sha) }
    }) {
        Refreshable(data) { diff ->
            LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(Space.l), verticalArrangement = Arrangement.spacedBy(Space.m)) {
                item { Readable { CommitHeader(diff, author, date) } }
                items(diff.files, key = { it.filename }) { file ->
                    Readable { FileCard(file, collapsed[file.filename] == true) { collapsed[file.filename] = collapsed[file.filename] != true } }
                }
            }
        }
    }
}

@Composable private fun CommitHeader(diff: CommitDiff, author: String, date: String) {
    val c = MaterialTheme.colorScheme
    val commit = Commit(diff.sha, diff.message, author.ifEmpty { null }, date.ifEmpty { null })
    Card {
        Column(Modifier.padding(Space.l), verticalArrangement = Arrangement.spacedBy(Space.s)) {
            Text(commit.title, style = MaterialTheme.typography.titleMedium)
            commit.body?.let { Text(it, style = MaterialTheme.typography.bodyMedium, color = c.onSurfaceVariant) }
            val meta = listOfNotNull(commit.author, relativeTime(commit.date)).joinToString(" · ")
            if (meta.isNotEmpty()) Text(meta, style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant)
            Row(Modifier.padding(top = Space.xs), horizontalArrangement = Arrangement.spacedBy(Space.m)) {
                Text(if (diff.files.size == 1) stringResource(R.string.data_files_changed_one) else stringResource(R.string.data_files_changed, diff.files.size),
                    Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
                Counts(diff.additions, diff.deletions)
            }
        }
    }
}

@Composable private fun Counts(additions: Long, deletions: Long) {
    Row(horizontalArrangement = Arrangement.spacedBy(Space.s)) {
        Text("+$additions", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.tertiary)
        Text("−$deletions", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.error)
    }
}

@Composable private fun FileCard(file: CommitFile, collapsed: Boolean, toggle: () -> Unit) {
    val c = MaterialTheme.colorScheme
    val state = stringResource(if (collapsed) R.string.data_collapsed else R.string.data_expanded)
    Card {
        Row(Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = toggle).semantics(mergeDescendants = true) { stateDescription = state }
            .heightIn(min = 52.dp).padding(start = Space.m, end = Space.l, top = Space.s, bottom = Space.s),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s)) {
            Icon(if (collapsed) Icons.AutoMirrored.Rounded.KeyboardArrowRight else Icons.Rounded.ExpandMore, null, Modifier.size(20.dp), tint = c.onSurfaceVariant)
            Column(Modifier.weight(1f)) {
                Text(file.filename.substringAfterLast('/'), style = MaterialTheme.typography.titleSmall.copy(fontFamily = FontFamily.Monospace),
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
                if ('/' in file.filename) Text(file.filename.substringBeforeLast('/'), style = MaterialTheme.typography.labelMedium, color = c.onSurfaceVariant,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Counts(file.additions, file.deletions)
        }
        if (!collapsed) {
            HorizontalDivider(color = c.outlineVariant)
            val patch = file.patch
            if (patch == null) CardNote(stringResource(R.string.data_no_patch))
            else Patch(patch)
        }
    }
}

/** Line numbers stay in place while the code scrolls sideways. */
@Composable private fun Patch(patch: String) {
    val all = remember(patch) { DiffLine.parse(patch) }
    val lines = all.take(MaxLines)
    val c = MaterialTheme.colorScheme
    val height = with(LocalDensity.current) { 19.sp.toDp() }
    val code = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace, fontSize = 12.sp, lineHeight = 17.sp)
    val digits = lines.maxOf { maxOf(it.old ?: 0, it.new ?: 0) }.toString().length
    val number = with(LocalDensity.current) { (7.4f * digits).sp.toDp() }
    @Composable fun tint(kind: DiffKind) = when (kind) {
        DiffKind.Addition -> c.tertiaryContainer.copy(alpha = 0.75f)
        DiffKind.Deletion -> c.errorContainer.copy(alpha = 0.85f)
        DiffKind.Hunk -> c.surfaceContainer
        DiffKind.Context -> c.surfaceContainerLowest
    }
    LeftToRight { Row(Modifier.fillMaxWidth().padding(vertical = Space.xs)) {
        Column {
            lines.forEach { line ->
                Row(Modifier.height(height).background(tint(line.kind)).padding(start = Space.s), verticalAlignment = Alignment.CenterVertically) {
                    listOf(line.old, line.new).forEach {
                        Text(it?.toString().orEmpty(), Modifier.width(number), style = code, fontSize = 11.sp, color = c.outline, textAlign = TextAlign.End, maxLines = 1, softWrap = false)
                        Spacer(Modifier.width(6.dp))
                    }
                    Text(when (line.kind) { DiffKind.Addition -> "+"; DiffKind.Deletion -> "−"; else -> " " }, Modifier.width(10.dp), style = code,
                        fontWeight = FontWeight.Bold, color = if (line.kind == DiffKind.Addition) c.tertiary else c.error)
                }
            }
        }
        BoxWithConstraints(Modifier.weight(1f)) {
            val visible = maxWidth
            SelectionContainer {
                Column(Modifier.horizontalScroll(rememberScrollState()).width(IntrinsicSize.Max).widthIn(min = visible)) {
                    lines.forEach { line ->
                        Box(Modifier.fillMaxWidth().height(height).background(tint(line.kind)).padding(start = 4.dp, end = Space.m), contentAlignment = Alignment.CenterStart) {
                            Text(line.text.replace("\t", "    "), style = code, color = if (line.kind == DiffKind.Hunk) c.onSurfaceVariant else c.onSurface,
                                maxLines = 1, softWrap = false)
                        }
                    }
                }
            }
        }
    } }
    if (all.size > lines.size) CardNote(stringResource(R.string.data_truncated, lines.size, all.size))
}
