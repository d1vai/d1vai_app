package ai.d1v.android.ui

import android.content.ClipboardManager
import android.content.Context
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ai.d1v.android.R
import ai.d1v.android.data.DotEnv
import ai.d1v.android.data.EnvExport
import ai.d1v.android.data.EnvScope
import ai.d1v.android.data.EnvVar
import ai.d1v.android.data.ProjectAdmin

private data class Variables(val dev: List<EnvVar>, val prod: List<EnvVar>)
private data class Editing(val scope: EnvScope, val variable: EnvVar?, val known: String?)

private const val HIDDEN = "••••••••"
private val EnvScope.title get() = if (this == EnvScope.DEV) R.string.project_development else R.string.project_production

@Composable internal fun ProjectEnvScreen(id: String) {
    val shell = LocalShell.current
    val nav = shell.nav
    val admin = rememberAdmin(id)
    val copy = rememberCopier()
    val data = rememberLoadable(id, "env") { Variables(admin.variables(EnvScope.DEV), admin.variables(EnvScope.PROD)) }
    var query by rememberSaveable { mutableStateOf("") }
    // Secrets live in memory only: nothing below is saved with the screen.
    var revealed by remember { mutableStateOf(setOf<Int>()) }
    var plain by remember { mutableStateOf<Map<Int, String>>(emptyMap()) }
    var editing by remember { mutableStateOf<Editing?>(null) }
    var importing by remember { mutableStateOf(false) }
    var exported by remember { mutableStateOf<EnvExport?>(null) }
    var deleting by remember { mutableStateOf<EnvVar?>(null) }
    val action = rememberAction()
    val deleted = stringResource(R.string.project_deleted)
    val upToDate = stringResource(R.string.project_hosting_up_to_date)
    val syncStarted = stringResource(R.string.project_sync_started)

    suspend fun plainValues(): Map<Int, String> {
        if (plain.isEmpty()) plain = admin.variables(EnvScope.DEV, showValues = true).filterNot { it.masked }.associate { it.id to it.value }
        return plain
    }
    fun saved() { plain = emptyMap(); revealed = emptySet(); data.reload(); nav.changed() }

    Page(stringResource(R.string.project_env), { nav.pop() }, actions = {
        IconAction(Icons.Rounded.Add, stringResource(R.string.project_add_variable), enabled = data.value != null) { editing = Editing(EnvScope.DEV, null, null) }
        OverflowMenu(listOf(
            MenuItem(stringResource(R.string.project_import_menu), Icons.Outlined.FileDownload) { importing = true },
            MenuItem(stringResource(R.string.project_export_menu), Icons.Outlined.FileUpload) { action.run { exported = admin.export() } },
            MenuItem(stringResource(R.string.project_sync_menu), Icons.Rounded.Sync) {
                action.run { shell.say(if (admin.sync()) upToDate else syncStarted) }
            },
        ), busy = action.busy)
    }) {
        Refreshable(data) { value ->
            ScrollBody {
                action.error?.let { Banner(it.string(), Tone.Danger) }
                if (value.dev.isEmpty() && value.prod.isEmpty()) {
                    EmptyState(Icons.Rounded.Key, stringResource(R.string.project_no_variables), stringResource(R.string.project_no_variables_message),
                        action = stringResource(R.string.project_add_variable)) { editing = Editing(EnvScope.DEV, null, null) }
                    SecondaryButton(stringResource(R.string.project_import_menu), icon = Icons.Outlined.FileDownload) { importing = true }
                } else {
                    SearchField(query, { query = it }, stringResource(R.string.project_search_variables))
                    listOf(EnvScope.DEV to value.dev, EnvScope.PROD to value.prod).forEach { (scope, all) ->
                        val visible = all.filter { query.isBlank() || it.key.contains(query.trim(), true) || it.description?.contains(query.trim(), true) == true }
                        SectionLabel(stringResource(scope.title) + if (all.isEmpty()) "" else " · ${all.size}")
                        Card {
                            if (visible.isEmpty()) Text(stringResource(when {
                                all.isNotEmpty() -> R.string.project_no_matches
                                scope == EnvScope.PROD -> R.string.project_no_prod_variables
                                else -> R.string.project_no_dev_variables
                            }), Modifier.padding(Space.l), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            visible.forEachIndexed { index, variable ->
                                if (index > 0) RowDivider()
                                val shown = variable.id in revealed
                                VariableRow(variable, if (!shown) null else if (!variable.masked) variable.value else plain[variable.id] ?: variable.preview ?: HIDDEN,
                                    toggle = {
                                        if (shown) revealed -= variable.id else {
                                            revealed += variable.id
                                            // Development values can be read in clear text; production ones never are.
                                            if (variable.scope == EnvScope.DEV && variable.masked && plain.isEmpty()) action.run { plainValues() }
                                        }
                                    },
                                    copyName = { copy(variable.key, false) },
                                    copyValue = {
                                        action.run {
                                            val text = if (variable.masked) plainValues()[variable.id] else variable.value
                                            if (text != null) copy(text, true)
                                        }
                                    },
                                    edit = {
                                        action.run {
                                            val known = if (!variable.masked) variable.value else if (variable.scope == EnvScope.DEV) plainValues()[variable.id] else null
                                            editing = Editing(variable.scope, variable, known)
                                        }
                                    },
                                    delete = { deleting = variable })
                            }
                        }
                        if (scope == EnvScope.PROD && all.isNotEmpty()) Footnote(stringResource(R.string.project_prod_masked_hint))
                    }
                }
            }
        }
    }
    editing?.let { target -> VariableEditor(admin, target, { editing = null }) { editing = null; saved() } }
    if (importing) ImportSheet(admin, { importing = false }) { importing = false; saved() }
    exported?.let { ExportSheet(it) { exported = null } }
    deleting?.let { variable ->
        Confirm(stringResource(R.string.project_delete_named, variable.key),
            stringResource(if (variable.scope == EnvScope.PROD) R.string.project_delete_prod_message else R.string.project_delete_dev_message),
            stringResource(R.string.project_delete_variable), danger = true, busy = action.busy, close = { deleting = null }) {
            action.run {
                try {
                    admin.deleteVariable(variable.scope, variable.id)
                    data.value = data.value?.let { v -> Variables(v.dev.filterNot { it.id == variable.id && variable.scope == EnvScope.DEV },
                        v.prod.filterNot { it.id == variable.id && variable.scope == EnvScope.PROD }) }
                    nav.changed()
                    shell.say(deleted)
                } finally { deleting = null }
            }
        }
    }
}

/** `value` is null while hidden. */
@Composable private fun VariableRow(variable: EnvVar, value: String?, toggle: () -> Unit, copyName: () -> Unit, copyValue: () -> Unit, edit: () -> Unit, delete: () -> Unit) {
    val c = MaterialTheme.colorScheme
    val names = listOf(R.string.project_copy_name, R.string.project_copy_value, R.string.project_edit_menu, R.string.project_delete_menu).map { stringResource(it) }
    Row(Modifier.fillMaxWidth().clickable(role = Role.Button, onClickLabel = stringResource(if (value == null) R.string.project_show_value else R.string.project_hide_value), onClick = toggle)
        .padding(start = Space.l, end = Space.xs, top = 10.dp, bottom = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(variable.key, Modifier.weight(1f, fill = false), style = MaterialTheme.typography.titleSmall.copy(fontSize = 14.sp), fontFamily = androidx.compose.ui.text.font.FontFamily.Monospace,
                    maxLines = 2, overflow = TextOverflow.Ellipsis)
                if (variable.managed || variable.locked) Icon(Icons.Rounded.Lock, stringResource(R.string.project_managed_by_d1v), Modifier.size(14.dp), tint = c.onSurfaceVariant)
            }
            Text(value ?: HIDDEN, style = MaterialTheme.typography.bodySmall, fontFamily = androidx.compose.ui.text.font.FontFamily.Monospace,
                color = if (value == null) c.outline else c.onSurface, maxLines = if (value == null) 1 else 6, overflow = TextOverflow.Ellipsis)
            variable.description?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis) }
        }
        OverflowMenu(buildList {
            add(MenuItem(names[0], Icons.Outlined.ContentCopy) { copyName() })
            if (variable.scope == EnvScope.DEV) add(MenuItem(names[1], Icons.Outlined.ContentPaste) { copyValue() })
            if (!variable.locked) {
                add(MenuItem(names[2], Icons.Outlined.Edit) { edit() })
                add(MenuItem(names[3], Icons.Outlined.Delete, danger = true) { delete() })
            }
        })
    }
}

@Composable private fun VariableEditor(admin: ProjectAdmin, target: Editing, close: () -> Unit, saved: () -> Unit) {
    val variable = target.variable
    var scope by remember { mutableStateOf(target.scope) }
    var key by remember { mutableStateOf(variable?.key.orEmpty()) }
    var value by remember { mutableStateOf(target.known.orEmpty()) }
    var description by remember { mutableStateOf(variable?.description.orEmpty()) }
    var sensitive by remember { mutableStateOf(variable?.sensitive ?: true) }
    val action = rememberAction()
    val shell = LocalShell.current
    val done = stringResource(R.string.project_saved)
    val valid = variable != null || (DotEnv.isValidKey(key) && value.isNotEmpty())
    Sheet(stringResource(if (variable == null) R.string.project_new_variable else R.string.project_edit_variable), close, dismissible = !action.busy) {
        SheetBody(bottom = {
            PrimaryButton(stringResource(R.string.ui_save), enabled = valid, busy = action.busy) {
                action.run {
                    val about = description.trim()
                    if (variable == null) admin.createVariable(scope, key, value, about, sensitive)
                    else admin.updateVariable(scope, variable.id, value.ifEmpty { null }, about, sensitive)
                    shell.say(done)
                    saved()
                }
            }
        }) {
            action.error?.let { Banner(it.string(), Tone.Danger) }
            if (variable == null) {
                Segmented(EnvScope.entries.map { it to stringResource(it.title) }, scope) { scope = it }
                Footnote(stringResource(if (scope == EnvScope.DEV) R.string.project_dev_scope_hint else R.string.project_prod_scope_hint))
            }
            Field(key, { key = it.uppercase().replace(' ', '_') }, stringResource(R.string.ui_name), placeholder = "API_KEY",
                enabled = variable == null && !action.busy,
                error = if (variable == null && key.isNotEmpty() && !DotEnv.isValidKey(key)) stringResource(R.string.project_key_invalid) else null,
                keyboard = KeyboardOptions(capitalization = KeyboardCapitalization.Characters, autoCorrectEnabled = false))
            Field(value, { value = it }, stringResource(R.string.project_value), enabled = !action.busy, singleLine = false, maxLines = 6,
                hint = if (variable != null && target.known == null) stringResource(R.string.project_keep_value) else null,
                keyboard = KeyboardOptions(autoCorrectEnabled = false, keyboardType = androidx.compose.ui.text.input.KeyboardType.Ascii))
            Field(description, { description = it }, stringResource(R.string.project_description_optional), enabled = !action.busy)
            Card { SwitchRow(stringResource(R.string.project_sensitive), sensitive, stringResource(R.string.project_sensitive_hint), enabled = !action.busy) { sensitive = it } }
        }
    }
}

@Composable private fun ImportSheet(admin: ProjectAdmin, close: () -> Unit, imported: () -> Unit) {
    var text by remember { mutableStateOf("") }
    var scope by remember { mutableStateOf(EnvScope.DEV) }
    var overwrite by remember { mutableStateOf(false) }
    val action = rememberAction()
    val context = LocalContext.current
    val shell = LocalShell.current
    val found = remember(text) { DotEnv.parse(text) }
    val resources = context.resources
    Sheet(stringResource(R.string.project_import_title), close, dismissible = !action.busy) {
        SheetBody(bottom = {
            PrimaryButton(stringResource(R.string.project_import), enabled = found.isNotEmpty(), busy = action.busy) {
                action.run {
                    val result = admin.import(scope, text, overwrite)
                    shell.say(resources.getString(R.string.project_import_result, result.created, result.updated, result.skipped))
                    imported()
                }
            }
        }) {
            action.error?.let { Banner(it.string(), Tone.Danger) }
            Field(text, { text = it }, stringResource(R.string.project_import_paste), placeholder = "API_KEY=sk-…\nDATABASE_URL=postgres://…",
                singleLine = false, minLines = 5, maxLines = 8, enabled = !action.busy,
                hint = if (text.isBlank()) null else pluralStringResource(R.plurals.project_variables_found, found.size, found.size),
                keyboard = KeyboardOptions(autoCorrectEnabled = false, keyboardType = androidx.compose.ui.text.input.KeyboardType.Ascii))
            SmallButton(stringResource(R.string.project_paste), icon = Icons.Outlined.ContentPaste, enabled = !action.busy) {
                val clip = (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).primaryClip
                clip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(context)?.toString()?.let { text = it }
            }
            Segmented(EnvScope.entries.map { it to stringResource(it.title) }, scope) { scope = it }
            Card {
                SwitchRow(stringResource(R.string.project_replace_existing), overwrite,
                    stringResource(if (overwrite) R.string.project_replace_on else R.string.project_replace_off), enabled = !action.busy) { overwrite = it }
            }
            if (found.isNotEmpty()) {
                SectionLabel(stringResource(R.string.project_preview))
                Card {
                    found.take(40).forEachIndexed { index, (key, value) ->
                        if (index > 0) RowDivider()
                        Row(Modifier.fillMaxWidth().padding(horizontal = Space.l, vertical = 10.dp), horizontalArrangement = Arrangement.spacedBy(Space.m)) {
                            Text(key, Modifier.weight(1f), style = MaterialTheme.typography.bodySmall, fontFamily = androidx.compose.ui.text.font.FontFamily.Monospace)
                            Text("•".repeat(value.length.coerceIn(4, 12)), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.outline)
                        }
                    }
                }
            }
        }
    }
}

@Composable private fun ExportSheet(export: EnvExport, close: () -> Unit) {
    val copy = rememberCopier()
    val context = LocalContext.current
    Sheet(export.filename, close) {
        SheetBody(bottom = {
            PrimaryButton(stringResource(R.string.ui_copy), icon = Icons.Outlined.ContentCopy, enabled = export.content.isNotEmpty()) { copy(export.content, true) }
            SecondaryButton(stringResource(R.string.project_share), icon = Icons.Rounded.Share, enabled = export.content.isNotEmpty()) { shareText(context, export.content) }
        }) {
            Banner(stringResource(R.string.project_export_warning), Tone.Warning)
            Card {
                androidx.compose.foundation.text.selection.SelectionContainer {
                    Text(export.content.trimEnd().ifEmpty { "# (empty)" }, Modifier.fillMaxWidth().padding(Space.l),
                        style = MaterialTheme.typography.bodySmall, fontFamily = androidx.compose.ui.text.font.FontFamily.Monospace)
                }
            }
        }
    }
}
