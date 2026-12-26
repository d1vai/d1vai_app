package ai.d1v.android.ui

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.outlined.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import ai.d1v.android.R
import ai.d1v.android.data.*

// ---- API keys ------------------------------------------------------------------------------

/** The sheets and dialog of the keys screen. The new secret lives only here. */
@Stable private class KeysState {
    var creating by mutableStateOf(false)
    var created by mutableStateOf<AccountNewKey?>(null)
    var copied by mutableStateOf(false)
    var removing by mutableStateOf<AccountApiKey?>(null)
}

@Composable internal fun ApiKeysScreen() {
    val shell = LocalShell.current
    val service = accountService()
    val data = rememberLoadable("keys") { service.apiKeys() }
    val create = rememberAccountAction("create")
    val remove = rememberAccountAction("remove")
    val state = rememberKept("state") { KeysState() }
    val start = { create.problem = null; state.creating = true }
    Page(stringResource(R.string.account_api_keys), { shell.nav.pop() },
        actions = { IconAction(Icons.Rounded.Add, stringResource(R.string.account_create_key), enabled = !create.busy, onClick = start) }) {
        Refreshable(data) { keys ->
            AccountColumn {
                remove.problem?.let { Banner(it.message(), Tone.Danger) }
                if (keys.isEmpty()) EmptyState(Icons.Outlined.Key, stringResource(R.string.account_no_keys), stringResource(R.string.account_no_keys_detail),
                    action = stringResource(R.string.account_create_key), onAction = start)
                else Section(footer = stringResource(R.string.account_keys_footer)) {
                    Card {
                        keys.forEachIndexed { index, key ->
                            if (index > 0) RowDivider()
                            KeyRow(key, !remove.busy) { state.removing = key }
                        }
                    }
                }
            }
        }
    }
    if (state.creating) CreateKeySheet(create, { state.creating = false }) { name ->
        create.run {
            state.copied = false
            state.created = service.createApiKey(name)
            state.creating = false
            data.reload()
        }
    }
    state.created?.let { NewKeySheet(it, state) }
    state.removing?.let { key ->
        Confirm(stringResource(R.string.account_delete_key_title, key.name), stringResource(R.string.account_delete_key_message),
            stringResource(R.string.account_delete_key), danger = true, close = { state.removing = null }) {
            state.removing = null
            remove.run {
                try {
                    service.deleteApiKey(key)
                    data.value = data.value?.filterNot { it.id == key.id }
                } finally { data.reload() }
            }
        }
    }
}

@Composable private fun KeyRow(key: AccountApiKey, enabled: Boolean, remove: () -> Unit) {
    val locale = accountLocale()
    var menu by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth().padding(start = Space.l, top = Space.m, bottom = Space.m), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                Text(key.name, Modifier.weight(1f, fill = false), style = MaterialTheme.typography.bodyLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (key.revoked) StatusPill(stringResource(R.string.account_revoked))
                else if (key.originApp.isNotEmpty()) StatusPill(key.originApp, Tone.Info, Icons.Rounded.Apps)
            }
            Text(key.prefix + "••••••••", style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                color = MaterialTheme.colorScheme.onSurfaceVariant)
            val used = billingDate(key.lastUsedAt)?.let { stringResource(R.string.account_last_used, formatAgo(it, locale)) }
                ?: stringResource(R.string.account_never_used)
            val created = billingDate(key.createdAt)?.let { stringResource(R.string.account_created_on, formatDay(it, locale)) }
            Text(listOfNotNull(created, used).joinToString(" · "), style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Box {
            IconAction(Icons.Rounded.MoreVert, stringResource(R.string.account_more), enabled = enabled,
                tint = MaterialTheme.colorScheme.onSurfaceVariant) { menu = true }
            DropdownMenu(menu, { menu = false }) {
                DropdownMenuItem({ Text(stringResource(R.string.account_delete), color = MaterialTheme.colorScheme.error) },
                    { menu = false; remove() }, leadingIcon = { Icon(Icons.Outlined.Delete, null, tint = MaterialTheme.colorScheme.error) })
            }
        }
    }
}

@Composable private fun CreateKeySheet(action: AccountAction, close: () -> Unit, create: (String) -> Unit) {
    var name by rememberSaveable { mutableStateOf("") }
    Sheet(stringResource(R.string.account_new_key), close, dismissible = !action.busy) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(start = Space.xl, end = Space.xl, bottom = Space.xxl), verticalArrangement = Arrangement.spacedBy(Space.m)) {
            val submit = { if (name.isNotBlank()) create(name.trim()) }
            Field(name, { name = it }, stringResource(R.string.account_key_name), hint = stringResource(R.string.account_key_name_hint),
                enabled = !action.busy, keyboard = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences, imeAction = ImeAction.Done),
                actions = KeyboardActions(onDone = { submit() }))
            action.problem?.let { Banner(it.message(), Tone.Danger) }
            PrimaryButton(stringResource(R.string.account_create), enabled = name.isNotBlank(), busy = action.busy, onClick = submit)
        }
    }
}

/** The only time the whole key can be copied, so the sheet stays until it was, or Done is pressed. */
@Composable private fun NewKeySheet(key: AccountNewKey, state: KeysState) {
    val context = LocalContext.current
    Sheet(stringResource(R.string.account_key_created), { if (state.copied) state.created = null }, dismissible = state.copied) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(start = Space.xl, end = Space.xl, bottom = Space.xxl), verticalArrangement = Arrangement.spacedBy(Space.m)) {
            Text(key.name, style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Card {
                SelectionContainer {
                    Text(key.secret, Modifier.padding(Space.l), style = MaterialTheme.typography.bodyMedium.copy(fontFamily = FontFamily.Monospace))
                }
            }
            Banner(stringResource(R.string.account_key_once), Tone.Warning)
            PrimaryButton(stringResource(if (state.copied) R.string.account_copied else R.string.account_copy_key),
                icon = if (state.copied) Icons.Rounded.Check else Icons.Rounded.ContentCopy) {
                copyText(context, key.secret, secret = true)
                state.copied = true
            }
            SecondaryButton(stringResource(R.string.ui_done)) { state.created = null }
        }
    }
}

// ---- GitHub --------------------------------------------------------------------------------

@Composable internal fun GitHubScreen() {
    val shell = LocalShell.current
    val service = accountService()
    val data = rememberLoadable("github") { service.gitHub() }
    val action = rememberAccountAction("github")
    val open = rememberLinkOpener()
    val noBrowser = stringResource(R.string.ui_error_browser)
    var awaiting by rememberSaveable { mutableStateOf(false) }
    var confirming by rememberKept("confirming") { mutableStateOf(false) }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { if (awaiting) { awaiting = false; data.reload() } }
    val connect = {
        action.run {
            if (open(service.gitHubConnectUrl())) awaiting = true else shell.say(noBrowser)
        }
    }
    Page(stringResource(R.string.account_connected), { shell.nav.pop() }) {
        Refreshable(data) { connection ->
            val state = connection.state
            AccountColumn {
                Section(footer = stringResource(if (connection.configured) R.string.account_github_footer else R.string.account_github_unavailable)) {
                    Card {
                        val login = connection.login.takeIf { it.isNotEmpty() && connection.connected }
                        ListRow("GitHub", subtitle = login?.let { "@$it" }, leading = { Avatar(connection.avatar, login ?: "GitHub", 44.dp) }, trailing = {
                            when (state) {
                                AccountGitHubState.Connected -> StatusPill(stringResource(R.string.account_github_connected), Tone.Success, Icons.Rounded.Check)
                                AccountGitHubState.NeedsReconnect -> StatusPill(stringResource(R.string.account_github_reconnect_needed), Tone.Warning)
                                AccountGitHubState.NotConnected -> StatusPill(stringResource(R.string.account_github_not_connected))
                            }
                        })
                    }
                }
                action.problem?.let { Banner(it.message(), Tone.Danger) }
                if (connection.configured) {
                    if (state != AccountGitHubState.Connected) PrimaryButton(
                        stringResource(if (state == AccountGitHubState.NeedsReconnect) R.string.account_github_reconnect else R.string.account_github_connect),
                        busy = action.busy, icon = Icons.AutoMirrored.Rounded.OpenInNew, onClick = connect)
                    if (awaiting) Footnote(stringResource(R.string.account_github_finish))
                    if (state != AccountGitHubState.NotConnected) Card {
                        ListRow(stringResource(R.string.account_github_disconnect), danger = true, enabled = !action.busy) { confirming = true }
                    }
                }
            }
        }
    }
    if (confirming) Confirm(stringResource(R.string.account_github_disconnect_title), stringResource(R.string.account_github_disconnect_message),
        stringResource(R.string.account_disconnect), danger = true, close = { confirming = false }) {
        confirming = false
        action.run { service.disconnectGitHub(); data.reload(); shell.nav.changed() }
    }
}

// ---- Invites -------------------------------------------------------------------------------

internal fun inviteLink(code: String): String =
    Uri.parse("https://www.d1v.ai/login").buildUpon().appendQueryParameter("invite", code).build().toString()

@Composable internal fun InvitesScreen() {
    val shell = LocalShell.current
    val service = accountService()
    val context = LocalContext.current
    val data = rememberLoadable("user") { service.user() }
    val people = rememberLoadable("invitees") { service.invitees() }
    val accept = rememberAccountAction("accept")
    var accepting by rememberKept("accepting") { mutableStateOf(false) }
    val copied = copiedMessage()
    Page(stringResource(R.string.account_invites), { shell.nav.pop() }) {
        Refreshable(data) { user ->
            AccountColumn {
                val code = user.inviteCode
                if (code.isNotEmpty()) Section(footer = stringResource(R.string.account_invite_footer)) {
                    Card {
                        Column(Modifier.fillMaxWidth().padding(Space.xl), horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(Space.xs)) {
                            Text(stringResource(R.string.account_invite_code), style = MaterialTheme.typography.titleSmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant)
                            SelectionContainer {
                                Text(code, style = MaterialTheme.typography.headlineMedium.copy(fontFamily = FontFamily.Monospace))
                            }
                        }
                        RowDivider()
                        ListRow(stringResource(R.string.account_copy_code), icon = Icons.Rounded.ContentCopy, trailing = {}) {
                            copyText(context, code); shell.say(copied)
                        }
                    }
                    PrimaryButton(stringResource(R.string.account_share_link), icon = Icons.Rounded.Share) {
                        val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, inviteLink(code))
                        runCatching { context.startActivity(Intent.createChooser(send, null)) }
                    }
                }
                if (!user.hasReferralCode) Card {
                    ListRow(stringResource(R.string.account_have_code), icon = Icons.Outlined.Redeem) { accept.problem = null; accepting = true }
                }
                Invitees(people)
            }
        }
    }
    if (accepting) {
        var code by rememberSaveable { mutableStateOf("") }
        val done = stringResource(R.string.account_accepted)
        Sheet(stringResource(R.string.account_enter_code), { accepting = false }, dismissible = !accept.busy) {
            Column(Modifier.verticalScroll(rememberScrollState()).padding(start = Space.xl, end = Space.xl, bottom = Space.xxl), verticalArrangement = Arrangement.spacedBy(Space.m)) {
                Field(code, { code = it }, stringResource(R.string.account_invite_code), enabled = !accept.busy,
                    keyboard = KeyboardOptions(capitalization = KeyboardCapitalization.Characters, autoCorrectEnabled = false))
                accept.problem?.let { Banner(it.message(), Tone.Danger) }
                PrimaryButton(stringResource(R.string.account_accept), enabled = code.isNotBlank(), busy = accept.busy) {
                    accept.run { service.acceptInvitation(code.trim()); accepting = false; data.reload(); shell.say(done) }
                }
            }
        }
    }
}

@Composable private fun ColumnScope.Invitees(people: Loadable<List<AccountUser>>) {
    val list = people.value
    when {
        list == null && people.error != 0 -> ErrorPanel(people.error, people::reload)
        list == null -> Progress()
        list.isEmpty() -> EmptyState(Icons.Outlined.PersonAddAlt, stringResource(R.string.account_no_invites), stringResource(R.string.account_no_invites_detail))
        else -> Section(stringResource(if (list.size == 1) R.string.account_one_joined else R.string.account_people_joined, list.size)) {
            Card {
                list.forEachIndexed { index, person ->
                    if (index > 0) RowDivider(68.dp)
                    ListRow(person.displayName, subtitle = person.email.takeIf { it.isNotEmpty() && it != person.displayName }, subtitleLines = 1,
                        leading = { Avatar(person.picture, person.displayName, 40.dp) })
                }
            }
        }
    }
}
