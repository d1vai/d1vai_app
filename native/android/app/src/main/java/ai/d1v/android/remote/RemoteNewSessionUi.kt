package ai.d1v.android.remote

import ai.d1v.android.R
import ai.d1v.android.ui.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp

/** Project, model, permission mode and the first message. */
@Composable internal fun NewSession(c: RemoteController, close: () -> Unit) {
    val folders = c.folderChoices
    var folder by remember { mutableStateOf("") }
    if (folder !in folders) folder = folders.firstOrNull().orEmpty()
    var catalog by remember { mutableStateOf<ModelCatalog?>(null) }
    var choice by remember { mutableStateOf<ModelChoice?>(null) }
    // Never Bypass Permissions by default: it is chosen, with the owner check, each time.
    var preset by remember { mutableStateOf("ask") }
    var confirmed by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf("") }
    var choosing by remember { mutableStateOf("") }
    LaunchedEffect(folder, c.ready) {
        if (folder.isEmpty() || !c.ready) return@LaunchedEffect
        c.modelsFor(folder)?.let { catalog = it; choice = it.default }
    }
    val reason = writeReason(c.ready, c.grant, preset)?.let { if (preset == "full_access" && c.ready) R.string.remote_r_bypass_full else it }
    Sheet(stringResource(R.string.remote_new_session), close, dismissible = message.isBlank() && !c.creating) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = Space.l).padding(bottom = Space.l),
            verticalArrangement = Arrangement.spacedBy(Space.m)) {
            c.createError?.let { Banner(it.string(), Tone.Danger) }
            SectionLabel(stringResource(R.string.remote_project))
            Card {
                if (folders.isEmpty()) ListRow(stringResource(R.string.remote_no_projects), subtitle = stringResource(R.string.remote_no_projects_hint), subtitleLines = 4)
                else ListRow(folderName(folder), subtitle = folder, subtitleLines = 1, onClick = { choosing = "folder" })
            }
            Card {
                ListRow(stringResource(R.string.remote_model), trailing = { ValueChoice(modelTitle(catalog, choice)) },
                    onClick = { choosing = "model" }, enabled = catalog != null)
                RowDivider()
                ListRow(stringResource(R.string.remote_permission_mode), trailing = { ValueChoice(stringResource(presetLabel(preset))) },
                    onClick = { choosing = "preset" })
            }
            Field(message, { message = it.take(100_000) }, stringResource(R.string.remote_first_message),
                placeholder = stringResource(R.string.remote_first_hint), singleLine = false, minLines = 4, maxLines = 10)
            reason?.let { Hint(stringResource(it)) }
            PrimaryButton(stringResource(R.string.remote_start), busy = c.creating,
                enabled = folder.isNotEmpty() && message.isNotBlank() && reason == null && c.mayCreate) {
                c.create(folder, preset, choice, message.trim(), confirmed, opened = close)
            }
            SecondaryButton(stringResource(R.string.ui_cancel), enabled = !c.creating, onClick = close)
        }
    }
    when (choosing) {
        "folder" -> Sheet(stringResource(R.string.remote_project), { choosing = "" }) {
            Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = Space.l).padding(bottom = Space.xl),
                verticalArrangement = Arrangement.spacedBy(Space.m)) {
                Card {
                    folders.forEachIndexed { index, item ->
                        if (index > 0) RowDivider()
                        ListRow(folderName(item), subtitle = item, subtitleLines = 1, onClick = { folder = item; choosing = "" },
                            trailing = { Selected(item == folder) })
                    }
                }
                Text(stringResource(R.string.remote_folders_hint), Modifier.padding(horizontal = Space.l), style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        "model" -> ModelSheet(catalog, choice, null, { choosing = "" }) { choice = it }
        "preset" -> PermissionSheet(preset, c.computer?.name.orEmpty(),
            { item -> writeReason(c.ready, c.grant, item)?.let { if (item == "full_access" && c.ready && c.grant != Grant.VIEW) R.string.remote_r_bypass_full else it } },
            { choosing = "" }) { item, owner -> preset = item; confirmed = owner }
    }
}

private fun folderName(folder: String) = folder.trimEnd('/').substringAfterLast('/').ifEmpty { folder }

@Composable private fun ValueChoice(value: String) {
    val color = MaterialTheme.colorScheme.onSurfaceVariant
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(value, Modifier.widthIn(max = 180.dp), style = MaterialTheme.typography.bodyMedium, color = color, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Icon(Icons.Rounded.UnfoldMore, null, Modifier.size(16.dp), tint = color)
    }
}
