package ai.d1v.android.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.outlined.TableChart
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material.icons.rounded.Key
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.max
import ai.d1v.android.R
import ai.d1v.android.data.Cells
import ai.d1v.android.data.Column as DataColumn
import ai.d1v.android.data.ColumnKind
import ai.d1v.android.data.Row as DataRow
import ai.d1v.android.data.RowDraft
import ai.d1v.android.data.Table

private const val PageSize = 50

/** The row open in the form; a null row is a new one. */
private class Editing(val row: DataRow?, columns: List<DataColumn>) {
    var draft by mutableStateOf(RowDraft.of(columns, row))
}

@Composable internal fun TableScreen(projectId: String, schema: String, name: String, environment: String) {
    val service = rememberProjectData()
    val nav = LocalShell.current.nav
    val entry = LocalEntry.current
    val say = LocalShell.current.say
    val copy = rememberCopy()
    val saved = stringResource(R.string.data_saved)
    val deleted = stringResource(R.string.data_deleted)
    var offset by rememberKept("offset") { mutableIntStateOf(0) }
    var editing by rememberKept("editing") { mutableStateOf<Editing?>(null) }
    var deleting by remember { mutableStateOf<DataRow?>(null) }
    val action = rememberAction()

    val tableData = rememberLoadable(projectId, schema, name, environment) {
        service.tables(projectId, environment).first { it.schema == schema && it.name == name }
    }
    val table = tableData.value
    val page = offset
    val rows = if (table == null) null else rememberLoadable(projectId, "rows", page) { service.rows(projectId, table, environment, PageSize, page) }
    // Columns from the schema, or from the first row when the schema lists none.
    val columns = table?.columns?.ifEmpty { rows?.value?.firstOrNull()?.keys?.sorted()?.map { DataColumn(it) }.orEmpty() }.orEmpty()
    val canEdit = table != null && !table.isView && columns.isNotEmpty()

    fun changed() { entry?.markStale(); nav.changed(); tableData.reload(); rows?.reload() }
    val noIdentity = stringResource(R.string.data_no_identity)
    fun askDelete(row: DataRow) {
        val t = table ?: return
        if (Cells.where(row, t).isEmpty()) action.problem = Problem(noIdentity, R.string.ui_error_request) else deleting = row
    }

    val target = editing
    if (target != null && table != null) {
        RowEditor(table, columns, environment, target, action, close = { editing = null; action.problem = null },
            copy = copy, delete = { askDelete(it) }) { insert, where, values ->
            action.run {
                if (insert) service.insertRow(projectId, table, environment, values)
                else service.updateRow(projectId, table, environment, where, values)
                say(saved)
                editing = null
                changed()
            }
        }
    } else {
        Page(name, { nav.pop() }, environmentName(environment), actions = {
            if (canEdit) IconAction(Icons.Rounded.Add, stringResource(R.string.data_add_row)) { action.problem = null; editing = Editing(null, columns) }
        }) {
            ProblemBanner(action.problem, Modifier.padding(horizontal = Space.l, vertical = Space.s))
            if (table == null || rows == null) {
                if (tableData.loading) SkeletonRows() else FailedState(tableData.error.takeIf { it != 0 } ?: R.string.ui_error_request, tableData::reload)
            } else {
                Box(Modifier.weight(1f)) {
                    Rows(table, columns, rows, page, canEdit, { action.problem = null; editing = Editing(null, columns) },
                        edit = { action.problem = null; editing = Editing(it, columns) }, copy = copy, delete = ::askDelete)
                }
                Pager(page, rows.value?.size ?: 0, environment, rows.loading, previous = { offset = maxOf(0, page - PageSize) }, next = { offset = page + PageSize })
            }
        }
    }

    deleting?.let { row ->
        Confirm(stringResource(R.string.data_delete_row_title),
            stringResource(if (environment == "prod") R.string.data_delete_row_prod else R.string.data_delete_row_detail),
            stringResource(R.string.data_delete_row), danger = true, busy = action.busy, close = { deleting = null }) {
            deleting = null
            val t = table ?: return@Confirm
            action.run {
                service.deleteRow(projectId, t, environment, Cells.where(row, t))
                say(deleted)
                editing = null
                changed()
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable private fun Rows(
    table: Table, columns: List<DataColumn>, rows: Loadable<List<DataRow>>, offset: Int, canEdit: Boolean,
    add: () -> Unit, edit: (DataRow) -> Unit, copy: (String) -> Unit, delete: (DataRow) -> Unit,
) {
    val list = rows.value
    PullToRefreshBox(isRefreshing = rows.loading && list != null, onRefresh = rows::reload, modifier = Modifier.fillMaxSize()) {
        when {
            list == null && rows.loading -> SkeletonRows()
            list == null -> FailedState(rows.error, rows::reload)
            list.isEmpty() -> LazyColumn(Modifier.fillMaxSize()) {
                item {
                    EmptyState(Icons.Outlined.TableChart, stringResource(if (offset == 0) R.string.data_no_rows else R.string.data_no_more_rows),
                        stringResource(if (offset == 0) R.string.data_empty_table else R.string.data_end_of_table),
                        action = if (canEdit && offset == 0) stringResource(R.string.data_add_row) else null, onAction = add)
                }
            }
            else -> Column {
                if (rows.error != 0) Banner(stringResource(rows.error), Tone.Danger, Modifier.padding(horizontal = Space.l),
                    action = stringResource(R.string.ui_retry), onAction = rows::reload)
                Grid(table, columns, list, canEdit, edit, copy, delete)
            }
        }
    }
}

/** A spreadsheet that scrolls both ways, with the column names staying at the top. */
@OptIn(ExperimentalFoundationApi::class)
@Composable private fun Grid(
    table: Table, columns: List<DataColumn>, rows: List<DataRow>, canEdit: Boolean,
    edit: (DataRow) -> Unit, copy: (String) -> Unit, delete: (DataRow) -> Unit,
) {
    val c = MaterialTheme.colorScheme
    val mono = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace)
    BoxWithConstraints(Modifier.fillMaxSize()) {
        // Short values get narrow columns, so more of a row is visible at once.
        val wanted = remember(columns, rows) {
            columns.map { column ->
                val longest = maxOf(column.name.length + 2, column.type.length, rows.maxOfOrNull { Cells.text(it[column.name])?.length ?: 4 } ?: 0)
                (longest.coerceIn(6, 24) * 8 + 24).dp
            }
        }
        val total = wanted.fold(0.dp) { a, b -> a + b }
        val scale = if (total < maxWidth) maxWidth / total else 1f
        val widths = wanted.map { it * scale }
        Column(Modifier.horizontalScroll(rememberScrollState()).width(max(total, maxWidth))) {
            Row(Modifier.fillMaxWidth().background(c.surfaceContainer).padding(vertical = Space.s)) {
                columns.forEachIndexed { i, column ->
                    val end = column.kind == ColumnKind.Integer || column.kind == ColumnKind.Decimal
                    Column(Modifier.width(widths[i]).padding(horizontal = Space.m), horizontalAlignment = if (end) Alignment.End else Alignment.Start) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.xs)) {
                            if (column.primary || column.name in table.primaryKey)
                                Icon(Icons.Rounded.Key, stringResource(R.string.data_primary_key), Modifier.size(12.dp), tint = c.primary)
                            Text(column.name, style = MaterialTheme.typography.titleSmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                        Text(column.type, style = MaterialTheme.typography.labelSmall, color = c.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
            LazyColumn(Modifier.fillMaxWidth().weight(1f)) {
                itemsIndexed(rows) { _, row ->
                    var menu by remember { mutableStateOf(false) }
                    Box {
                        Column(Modifier.fillMaxWidth().background(c.surfaceContainerLowest)
                            .combinedClickable(onLongClickLabel = stringResource(R.string.data_row_actions), onLongClick = { menu = true }) {
                                if (canEdit) edit(row) else menu = true
                            }) {
                            Row(Modifier.heightIn(min = 48.dp), verticalAlignment = Alignment.CenterVertically) {
                                columns.forEachIndexed { i, column ->
                                    val text = Cells.text(row[column.name])
                                    val number = column.kind == ColumnKind.Integer || column.kind == ColumnKind.Decimal
                                    Text(text?.replace('\n', ' ') ?: stringResource(R.string.data_null_value), Modifier.width(widths[i]).padding(horizontal = Space.m),
                                        style = mono, color = if (text == null) c.outline else c.onSurface, maxLines = 1, overflow = TextOverflow.Ellipsis,
                                        textAlign = if (number) TextAlign.End else TextAlign.Start)
                                }
                            }
                            HorizontalDivider(color = c.outlineVariant)
                        }
                        DropdownMenu(menu, { menu = false }, containerColor = c.surfaceContainerLowest) {
                            if (canEdit) DropdownMenuItem({ Text(stringResource(R.string.data_edit_row)) }, { menu = false; edit(row) },
                                leadingIcon = { Icon(Icons.Rounded.Edit, null) })
                            DropdownMenuItem({ Text(stringResource(R.string.data_copy_json)) }, { menu = false; copy(Cells.json(row)) },
                                leadingIcon = { Icon(Icons.Rounded.ContentCopy, null) })
                            if (canEdit) DropdownMenuItem({ Text(stringResource(R.string.data_delete_row), color = c.error) }, { menu = false; delete(row) },
                                leadingIcon = { Icon(Icons.Rounded.Delete, null, tint = c.error) })
                        }
                    }
                }
            }
        }
    }
}

@Composable private fun Pager(offset: Int, count: Int, environment: String, busy: Boolean, previous: () -> Unit, next: () -> Unit) {
    val c = MaterialTheme.colorScheme
    HorizontalDivider(color = c.outlineVariant)
    Row(Modifier.fillMaxWidth().background(c.surfaceContainerLow).padding(horizontal = Space.s), verticalAlignment = Alignment.CenterVertically) {
        IconAction(Icons.AutoMirrored.Rounded.KeyboardArrowLeft, stringResource(R.string.data_previous_page), enabled = offset > 0 && !busy, onClick = previous)
        Text(if (count > 0) stringResource(R.string.data_row_range, offset + 1, offset + count) else environmentName(environment),
            Modifier.weight(1f), style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant, textAlign = TextAlign.Center)
        IconAction(Icons.AutoMirrored.Rounded.KeyboardArrowRight, stringResource(R.string.data_next_page), enabled = count >= PageSize && !busy, onClick = next)
    }
}

/** One input per column, for adding or editing a row. Nothing is sent before it is confirmed. */
@Composable private fun RowEditor(
    table: Table, columns: List<DataColumn>, environment: String, editing: Editing, action: Action,
    close: () -> Unit, copy: (String) -> Unit, delete: (DataRow) -> Unit,
    send: (insert: Boolean, where: DataRow, values: DataRow) -> Unit,
) {
    val row = editing.row
    var invalid by remember(editing) { mutableStateOf<String?>(null) }
    var pending by remember(editing) { mutableStateOf<Pair<DataRow, DataRow>?>(null) }
    BackHandler { if (!action.busy) close() }
    val noIdentity = stringResource(R.string.data_no_identity)
    val invalidText = stringResource(R.string.data_invalid_value)

    fun save() {
        invalid = null
        action.problem = null
        try {
            if (row == null) pending = emptyMap<String, Any>() to editing.draft.insertValues(columns)
            else {
                val values = editing.draft.updateValues(columns)
                val where = Cells.where(row, table)
                when {
                    values.isEmpty() -> close()
                    where.isEmpty() -> invalid = noIdentity
                    else -> pending = where to values
                }
            }
        } catch (e: RowDraft.Invalid) {
            invalid = String.format(invalidText, e.column, e.type)
        }
    }

    Page(stringResource(if (row == null) R.string.data_new_row else R.string.data_edit_row), { if (!action.busy) close() },
        "${table.label} · ${environmentName(environment)}", actions = {
            if (row != null) IconAction(Icons.Rounded.ContentCopy, stringResource(R.string.data_copy_json)) { copy(Cells.json(row)) }
        }) {
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(Space.l), verticalArrangement = Arrangement.spacedBy(Space.l)) {
            if (environment == "prod") item { Readable { Banner(stringResource(R.string.data_prod_warning), Tone.Warning) } }
            columns.forEach { column ->
                item(column.name) {
                    Readable {
                        ColumnInput(column, column.primary || column.name in table.primaryKey, row == null,
                            editing.draft.fields[column.name] ?: RowDraft.Field("", false), !action.busy) { editing.draft = editing.draft.set(column.name, it) }
                    }
                }
            }
            item {
                Readable {
                    Column(verticalArrangement = Arrangement.spacedBy(Space.m)) {
                        invalid?.let { Banner(it, Tone.Danger) }
                        ProblemBanner(action.problem)
                        PrimaryButton(stringResource(if (row == null) R.string.data_add_row else R.string.ui_save), busy = action.busy, onClick = ::save)
                        if (row != null) TextButton({ delete(row) }, Modifier.fillMaxWidth().heightIn(min = 48.dp), enabled = !action.busy) {
                            Text(stringResource(R.string.data_delete_row), style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.error)
                        }
                    }
                }
            }
        }
    }

    pending?.let { (where, values) ->
        Confirm(stringResource(if (row == null) R.string.data_insert_title else R.string.data_update_title),
            stringResource(if (environment == "prod") R.string.data_change_prod else R.string.data_change_dev),
            stringResource(if (row == null) R.string.data_add_row else R.string.ui_save), close = { pending = null }) {
            pending = null
            send(row == null, where, values)
        }
    }
}

@Composable private fun ColumnInput(column: DataColumn, key: Boolean, isNew: Boolean, field: RowDraft.Field, enabled: Boolean, set: (RowDraft.Field) -> Unit) {
    val c = MaterialTheme.colorScheme
    val automatic = isNew && (column.hasDefault || column.nullable)
    val label = "${column.name}  ·  ${column.type}" + if (key) "  ·  ${stringResource(R.string.data_primary_key)}" else ""
    val nullText = stringResource(R.string.data_null_value)
    if (column.kind == ColumnKind.Bool) {
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(label, Modifier.padding(horizontal = Space.xs), style = MaterialTheme.typography.titleSmall, color = c.onSurfaceVariant)
            val options = listOfNotNull(if (isNew) "" to stringResource(R.string.data_automatic) else null, "true" to "true", "false" to "false",
                if (column.nullable) "null" to nullText else null)
            Segmented(options, if (field.isNull) "null" else field.text) {
                if (enabled) set(if (it == "null") field.copy(isNull = true) else RowDraft.Field(it, false))
            }
        }
        return
    }
    val numeric = column.kind == ColumnKind.Integer || column.kind == ColumnKind.Decimal
    val toggle = stringResource(R.string.data_set_null)
    Field(if (field.isNull) "" else field.text, { set(field.copy(text = it)) }, label,
        placeholder = when { field.isNull -> nullText; automatic -> stringResource(R.string.data_automatic); else -> stringResource(R.string.data_value) },
        enabled = enabled && !field.isNull, singleLine = false, maxLines = 6,
        keyboard = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false,
            keyboardType = if (numeric) KeyboardType.Ascii else KeyboardType.Text),
        trailing = if (!column.nullable) null else ({
            FilterChip(field.isNull, { set(field.copy(isNull = !field.isNull)) }, { Text(nullText, style = MaterialTheme.typography.labelMedium) },
                Modifier.padding(end = Space.s).semantics { contentDescription = toggle }, enabled = enabled)
        }))
}
