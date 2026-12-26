package ai.d1v.android.ui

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
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ai.d1v.android.R
import ai.d1v.android.data.ProjectAdmin
import ai.d1v.android.data.ProjectInfo

private val Suggestions = listOf("🚀", "✨", "🛍️", "💐", "📒", "🎹", "🥾", "🥫", "🎨", "📚", "🧪", "🎮", "🏠", "🍽️", "💬", "📈", "🗺️", "🎧")

/** Keeps the last emoji typed, however many code points it has. */
internal fun lastEmoji(text: String): String {
    if (text.isEmpty()) return ""
    val characters = java.text.BreakIterator.getCharacterInstance().apply { setText(text) }
    val end = characters.last()
    return text.substring(characters.previous().coerceAtLeast(0), end)
}

internal fun isEmail(text: String): Boolean {
    val parts = text.split('@')
    return parts.size == 2 && parts[0].isNotEmpty() && '.' in parts[1].trim('.') && ' ' !in text
}

@Composable internal fun ProjectSettingsScreen(id: String) {
    val nav = LocalShell.current.nav
    val admin = rememberAdmin(id)
    val data = rememberLoadable(id, "settings") { admin.project() }
    Page(stringResource(R.string.project_edit_title), { nav.pop() }) {
        Refreshable(data) { SettingsForm(admin, it) }
    }
}

@Composable private fun SettingsForm(admin: ProjectAdmin, project: ProjectInfo) {
    val shell = LocalShell.current
    val nav = shell.nav
    var name by rememberSaveable { mutableStateOf(project.name) }
    var summary by rememberSaveable { mutableStateOf(project.summary) }
    var emoji by rememberSaveable { mutableStateOf(project.emoji.orEmpty()) }
    var transferring by rememberSaveable { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    val save = rememberAction()
    val delete = rememberAction()
    val saved = stringResource(R.string.project_saved)
    val changed = name.trim() != project.name || summary != project.summary || emoji != project.emoji.orEmpty()

    ScrollBody {
        save.error?.let { Banner(it.string(), Tone.Danger) }
        delete.error?.let { Banner(it.string(), Tone.Danger) }
        Field(name, { name = it }, stringResource(R.string.project_name), enabled = !save.busy)
        Field(summary, { summary = it }, stringResource(R.string.ui_description), placeholder = stringResource(R.string.project_description_placeholder),
            singleLine = false, minLines = 3, maxLines = 8, enabled = !save.busy)
        SectionLabel(stringResource(R.string.project_icon))
        Card {
            Row(Modifier.padding(Space.l), verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(Space.m)) {
                EmojiAvatar(emoji, 56.dp)
                Field(emoji, { emoji = lastEmoji(it) }, stringResource(R.string.project_emoji), enabled = !save.busy)
            }
            EmojiGrid(emoji, !save.busy) { emoji = it }
        }
        PrimaryButton(stringResource(R.string.ui_save), enabled = changed && name.isNotBlank(), busy = save.busy) {
            save.run {
                admin.update(name.trim(), summary.trim(), emoji)
                shell.say(saved)
                nav.pop(changed = true)
            }
        }
        Spacer(Modifier.height(Space.s))
        Card {
            ListRow(stringResource(R.string.project_transfer_menu), icon = Icons.Rounded.SwapHoriz) { transferring = true }
            RowDivider(IconRowInset)
            ListRow(stringResource(R.string.project_delete_project_menu), icon = Icons.Outlined.Delete, danger = true, enabled = !delete.busy) { deleting = true }
        }
        Footnote(stringResource(R.string.project_danger_hint))
    }
    if (transferring) TransferSheet(admin, project.name) { transferring = false }
    if (deleting) Confirm(stringResource(R.string.project_delete_named, project.name),
        stringResource(if (project.deviceDefault) R.string.project_delete_device_message else R.string.project_delete_message),
        stringResource(R.string.project_delete_project), danger = true, busy = delete.busy, close = { deleting = false }) {
        delete.run {
            try {
                admin.delete()
                nav.pop(changed = true)
                nav.popToRoot()
            } finally { deleting = false }
        }
    }
}

/** Six to a row on a phone; every cell is a full touch target. */
@Composable private fun EmojiGrid(current: String, enabled: Boolean, pick: (String) -> Unit) {
    BoxWithConstraints(Modifier.fillMaxWidth().padding(horizontal = Space.s).padding(bottom = Space.s)) {
        val columns = (maxWidth / 52.dp).toInt().coerceIn(1, 9).let { if (it in 7..8) 6 else it }
        Column {
            Suggestions.chunked(columns).forEach { row ->
                Row(Modifier.fillMaxWidth()) {
                    row.forEach { candidate ->
                        Box(Modifier.weight(1f).height(48.dp), contentAlignment = Alignment.Center) {
                            Surface(selected = candidate == current, onClick = { pick(candidate) }, enabled = enabled,
                                modifier = Modifier.size(44.dp).semantics { contentDescription = candidate }, shape = MaterialTheme.shapes.small,
                                color = if (candidate == current) MaterialTheme.colorScheme.primaryContainer else androidx.compose.ui.graphics.Color.Transparent) {
                                Box(contentAlignment = Alignment.Center) { Text(candidate, fontSize = 24.sp) }
                            }
                        }
                    }
                    repeat(columns - row.size) { Spacer(Modifier.weight(1f)) }
                }
            }
        }
    }
}

@Composable private fun TransferSheet(admin: ProjectAdmin, projectName: String, close: () -> Unit) {
    val shell = LocalShell.current
    var email by rememberSaveable { mutableStateOf("") }
    var confirm by remember { mutableStateOf(false) }
    val action = rememberAction()
    val sent = stringResource(R.string.project_transfer_sent)
    val address = email.trim()
    Sheet(stringResource(R.string.project_transfer_title), close, dismissible = !action.busy) {
        SheetBody(bottom = {
            PrimaryButton(stringResource(R.string.project_transfer), enabled = isEmail(address), busy = action.busy) { confirm = true }
        }) {
            Field(email, { email = it; action.error = null }, stringResource(R.string.project_new_owner), placeholder = "name@example.com",
                hint = stringResource(R.string.project_transfer_hint), error = action.error?.string(), enabled = !action.busy,
                keyboard = KeyboardOptions(keyboardType = KeyboardType.Email, imeAction = ImeAction.Done, autoCorrectEnabled = false))
        }
    }
    if (confirm) Confirm(stringResource(R.string.project_transfer_confirm, projectName, address),
        stringResource(R.string.project_transfer_confirm_message), stringResource(R.string.project_transfer_send), danger = true,
        close = { confirm = false }) {
        confirm = false
        action.run { admin.transfer(address); shell.say(sent); close() }
    }
}
