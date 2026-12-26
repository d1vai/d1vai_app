package ai.d1v.android.ui

import ai.d1v.android.R
import ai.d1v.android.data.ApiFailure
import ai.d1v.android.data.FileNode
import ai.d1v.android.data.ProjectFiles
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.outlined.*
import androidx.compose.material.icons.rounded.Folder
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.HourglassBottom
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.SearchOff
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp

/** Routes: files(projectId, projectName), files/view(projectId, path) */
@Composable internal fun FilesRoutes(route: Route) {
    if (route.name == "files/view") FileViewScreen(route.arg(0), route.arg(1)) else FilesScreen(route.arg(0), route.arg(1))
}

private data class Tree(val root: FileNode?, val hoursExhausted: Boolean)

@Composable internal fun rememberFileSession(projectId: String): FileSession {
    val shell = LocalShell.current
    val entry = LocalEntry.current
    val here = rememberCoroutineScope()
    return remember(entry, projectId) {
        entry?.kept?.getOrPut("files.session.$projectId") { FileSession(ProjectFiles(shell.api, projectId), entry.scope) } as FileSession?
            ?: FileSession(ProjectFiles(shell.api, projectId), here)
    }
}

@Composable private fun FilesScreen(projectId: String, projectName: String) {
    val shell = LocalShell.current
    val files = remember(shell.api, projectId) { ProjectFiles(shell.api, projectId) }
    val data = rememberLoadable(projectId) {
        try { Tree(files.tree(), false) }
        catch (e: ApiFailure) { if (e.code == 40302) Tree(null, true) else throw e }
    }
    val session = rememberFileSession(projectId)
    var query by rememberSaveable { mutableStateOf("") }
    var open by rememberSaveable { mutableStateOf(listOf<String>()) }
    // What the discard dialog goes on to do.
    var pending by remember { mutableStateOf<(() -> Unit)?>(null) }
    fun guard(next: () -> Unit) { if (session.dirty) pending = next else next() }
    val back = { guard { session.close(); shell.nav.pop() } }
    BackHandler(session.dirty) { back() }

    Page(stringResource(R.string.ui_files), back, projectName.ifBlank { null }) {
        BoxWithConstraints(Modifier.fillMaxSize()) {
            val wide = maxWidth >= 620.dp
            val tree: @Composable (Modifier) -> Unit = { modifier ->
                Column(modifier.fillMaxHeight()) {
                    if (data.value?.root?.children?.isNotEmpty() == true) SearchField(query, { query = it }, stringResource(R.string.files_search),
                        Modifier.padding(horizontal = Space.l).padding(bottom = Space.s))
                    Refreshable(data) { value ->
                        val root = value.root
                        if (root == null) HoursExhausted { shell.nav.push("account/plan") }
                        else FileTree(root, query, open.toSet(), if (wide) session.path else null,
                            toggle = { path -> open = if (path in open) open - path else open + path }) { node ->
                            if (wide) { if (node.path != session.path) guard { session.open(node.path) } }
                            else shell.nav.push("files/view", projectId, node.path)
                        }
                    }
                }
            }
            if (wide) Row(Modifier.fillMaxSize()) {
                tree(Modifier.width(300.dp))
                VerticalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                Column(Modifier.weight(1f).fillMaxHeight()) {
                    if (session.path == null) EmptyState(Icons.Outlined.Description, stringResource(R.string.files_select_title),
                        stringResource(R.string.files_select_message))
                    else {
                        FilePaneHeader(session)
                        FileViewer(session)
                    }
                }
            } else tree(Modifier.fillMaxWidth())
        }
    }
    pending?.let { next ->
        DiscardChanges(close = { pending = null }) { pending = null; session.cancel(); next() }
    }
}

@Composable internal fun DiscardChanges(close: () -> Unit, discard: () -> Unit) {
    AlertDialog(close, title = { Text(stringResource(R.string.files_discard_title), style = MaterialTheme.typography.titleLarge) },
        containerColor = MaterialTheme.colorScheme.surfaceContainerLowest,
        confirmButton = { TextButton(discard) { Text(stringResource(R.string.files_discard), color = MaterialTheme.colorScheme.error) } },
        dismissButton = { TextButton(close) { Text(stringResource(R.string.files_keep_editing)) } })
}

@Composable private fun HoursExhausted(plans: () -> Unit) {
    LazyColumn(Modifier.fillMaxSize()) {
        item {
            EmptyState(Icons.Rounded.HourglassBottom, stringResource(R.string.projects_hours_title), stringResource(R.string.files_hours_message),
                action = stringResource(R.string.projects_view_plans), onAction = plans)
        }
    }
}

@Composable private fun FileTree(
    root: FileNode, query: String, open: Set<String>, selected: String?, toggle: (String) -> Unit, pick: (FileNode) -> Unit,
) {
    val searching = query.isNotBlank()
    val rows = remember(root, query, open) { if (searching) root.search(query).map { it to 0 } else root.visible(open) }
    Readable(Modifier.fillMaxSize()) {
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = Space.xl)) {
            if (root.children.isEmpty()) item {
                EmptyState(Icons.Outlined.Folder, stringResource(R.string.files_empty_title), stringResource(R.string.files_empty_message))
            } else if (rows.isEmpty()) item {
                EmptyState(Icons.Rounded.SearchOff, stringResource(R.string.files_no_match), stringResource(R.string.projects_no_match_message, query.trim()))
            }
            items(rows, key = { it.first.path }) { (node, depth) ->
                FileRow(node, depth, node.path in open, node.path == selected, searching) {
                    if (node.isDirectory) toggle(node.path) else pick(node)
                }
            }
        }
    }
}

@Composable private fun FileRow(node: FileNode, depth: Int, expanded: Boolean, selected: Boolean, showPath: Boolean, onClick: () -> Unit) {
    val c = MaterialTheme.colorScheme
    val state = if (node.isDirectory) stringResource(if (expanded) R.string.files_expanded else R.string.files_collapsed) else null
    Row(Modifier.fillMaxWidth().padding(horizontal = Space.s)
        .background(if (selected) c.primaryContainer else androidx.compose.ui.graphics.Color.Transparent, MaterialTheme.shapes.small)
        .clickable(role = Role.Button, onClick = onClick)
        .semantics(mergeDescendants = true) { if (state != null) stateDescription = state }
        .heightIn(min = 48.dp).padding(start = Space.s + 20.dp * minOf(depth, 8), end = Space.s),
        verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(20.dp)) {
            if (node.isDirectory) Icon(if (expanded) Icons.Rounded.KeyboardArrowDown else Icons.AutoMirrored.Rounded.KeyboardArrowRight, null,
                Modifier.size(20.dp), tint = c.outline)
        }
        Icon(if (node.isDirectory) if (expanded) Icons.Rounded.FolderOpen else Icons.Rounded.Folder else fileIcon(node), null,
            Modifier.padding(start = Space.xs, end = Space.m).size(20.dp), tint = if (node.isDirectory) c.primary else c.onSurfaceVariant)
        Column(Modifier.weight(1f).padding(vertical = 4.dp)) {
            Text(node.name, style = MaterialTheme.typography.bodyLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (showPath && node.path != node.name) Text(node.path.substringBeforeLast('/'), style = MaterialTheme.typography.bodySmall,
                color = c.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

private fun fileIcon(node: FileNode): ImageVector = if (node.isImage) Icons.Outlined.Image else when (node.extension) {
    "md", "txt" -> Icons.Outlined.Description
    "json", "yml", "yaml", "toml", "env" -> Icons.Outlined.Settings
    "css", "scss" -> Icons.Outlined.Brush
    "sql" -> Icons.Outlined.Storage
    "ts", "tsx", "js", "jsx", "swift", "kt", "py", "go", "rs", "html" -> Icons.Outlined.Code
    else -> Icons.Outlined.InsertDriveFile
}
