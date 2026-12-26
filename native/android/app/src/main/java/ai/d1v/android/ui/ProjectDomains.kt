package ai.d1v.android.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.KeyboardActions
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
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import ai.d1v.android.R
import ai.d1v.android.data.DnsRecord
import ai.d1v.android.data.Domain
import ai.d1v.android.data.DomainName
import ai.d1v.android.data.ProjectAdmin
import ai.d1v.android.data.webAddress

@Composable internal fun ProjectDomainsScreen(id: String) {
    val shell = LocalShell.current
    val nav = shell.nav
    val admin = rememberAdmin(id)
    val data = rememberLoadable(id, "domains") { admin.domains() }
    var adding by rememberSaveable { mutableStateOf(false) }
    var removing by remember { mutableStateOf<Domain?>(null) }
    var toggled by rememberSaveable { mutableStateOf(listOf<Int>()) }
    val action = rememberAction()
    var checking by remember { mutableStateOf<Int?>(null) }
    val verifiedText = stringResource(R.string.project_domain_verified)
    val notYet = stringResource(R.string.project_dns_not_visible)

    Page(stringResource(R.string.ui_domains), { nav.pop() }, actions = {
        IconAction(Icons.Rounded.Add, stringResource(R.string.project_add_domain), enabled = data.value != null) { adding = true }
    }) {
        Refreshable(data) { list ->
            ScrollBody {
                action.error?.let { Banner(it.string(), Tone.Danger) }
                list.platform?.let { platform ->
                    webAddress(platform)?.let { url ->
                        Card { LinkRow(stringResource(R.string.project_builtin_address), url, Icons.Rounded.VerifiedUser) }
                        Footnote(stringResource(R.string.project_builtin_hint))
                    }
                }
                if (list.domains.isEmpty()) {
                    EmptyState(Icons.Rounded.Language, stringResource(R.string.project_no_domains), stringResource(R.string.project_no_domains_message),
                        action = stringResource(R.string.project_add_domain)) { adding = true }
                } else {
                    SectionLabel(stringResource(R.string.project_custom_domains))
                    list.domains.forEach { domain ->
                        // Domains that still need records start open.
                        val expanded = (domain.id in toggled) == domain.verified
                        DomainCard(domain, expanded, checking == domain.id, action.busy,
                            toggle = { toggled = if (domain.id in toggled) toggled - domain.id else toggled + domain.id },
                            remove = { removing = domain }) {
                            checking = domain.id
                            action.run {
                                try {
                                    val updated = admin.verifyDomain(domain.id)
                                    data.value = data.value?.let { v -> v.copy(domains = v.domains.map { if (it.id == domain.id) updated else it }) }
                                    shell.say(if (updated.verified) verifiedText else notYet)
                                } finally { checking = null }
                            }
                        }
                    }
                    if (list.domains.any { !it.verified }) Footnote(stringResource(R.string.project_dns_hint))
                }
            }
        }
    }
    if (adding) AddDomain(admin, { adding = false }) { added ->
        adding = false
        data.value = data.value?.let { v -> v.copy(domains = v.domains.filterNot { it.id == added.id } + added) }
        nav.changed()
    }
    removing?.let { domain ->
        Confirm(stringResource(R.string.project_remove_named, domain.name), stringResource(R.string.project_remove_domain_message),
            stringResource(R.string.project_remove_domain), danger = true, busy = action.busy, close = { removing = null }) {
            action.run {
                try {
                    admin.deleteDomain(domain.id)
                    data.value = data.value?.let { v -> v.copy(domains = v.domains.filterNot { it.id == domain.id }) }
                    nav.changed()
                } finally { removing = null }
            }
        }
    }
}

@Composable internal fun Footnote(text: String) =
    Text(text, Modifier.padding(horizontal = Space.xs), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)

@Composable private fun DomainCard(domain: Domain, expanded: Boolean, checking: Boolean, busy: Boolean, toggle: () -> Unit, remove: () -> Unit, verify: () -> Unit) {
    val c = MaterialTheme.colorScheme
    val open = rememberLinkOpener()
    val copy = rememberCopier()
    val openLabel = stringResource(R.string.project_open_browser)
    val copyLabel = stringResource(R.string.project_copy_domain)
    val removeLabel = stringResource(R.string.project_remove_menu)
    Card {
        Row(Modifier.fillMaxWidth().clickable(role = Role.Button, onClickLabel = stringResource(R.string.project_dns_records), onClick = toggle)
            .padding(start = Space.l, end = Space.xs, top = Space.s, bottom = Space.s), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(Space.xs)) {
                Text(domain.name, style = MaterialTheme.typography.titleMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Row(horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                    if (domain.verified) StatusPill(stringResource(R.string.project_verified), Tone.Success, Icons.Rounded.Check)
                    else StatusPill(stringResource(R.string.project_waiting_dns), Tone.Warning, Icons.Rounded.HourglassEmpty)
                    if (domain.primary) StatusPill(stringResource(R.string.project_primary), Tone.Info, Icons.Rounded.Star)
                }
            }
            Icon(if (expanded) Icons.Rounded.ExpandLess else Icons.Rounded.ExpandMore, null, tint = c.outline)
            OverflowMenu(buildList {
                if (domain.verified) webAddress(domain.name)?.let { url -> add(MenuItem(openLabel, Icons.Rounded.OpenInBrowser) { open(url) }) }
                add(MenuItem(copyLabel, Icons.Outlined.ContentCopy) { copy(domain.name, false) })
                add(MenuItem(removeLabel, Icons.Outlined.Delete, danger = true, enabled = !busy) { remove() })
            })
        }
        if (expanded) Column(Modifier.padding(horizontal = Space.l).padding(bottom = Space.l), verticalArrangement = Arrangement.spacedBy(Space.s)) {
            domain.error?.takeIf { !domain.verified }?.let { Banner(it, Tone.Warning) }
            if (domain.records.isEmpty()) Text(stringResource(if (domain.verified) R.string.project_dns_ok else R.string.project_dns_none),
                style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant)
            else domain.records.forEach { Record(it) }
            if (!domain.verified) SmallButton(stringResource(if (checking) R.string.project_checking_dns else R.string.project_verify),
                enabled = !busy, busy = checking, prominent = true, icon = Icons.Rounded.VerifiedUser, onClick = verify)
        }
    }
}

@Composable private fun Record(record: DnsRecord) {
    val c = MaterialTheme.colorScheme
    val copy = rememberCopier()
    Column(Modifier.fillMaxWidth().background(c.surfaceContainer, MaterialTheme.shapes.small).padding(start = Space.m, top = Space.s, bottom = Space.xs)) {
        @Composable fun line(label: Int, value: String, copyLabel: Int?) {
            Row(Modifier.fillMaxWidth().heightIn(min = if (copyLabel != null) 40.dp else 24.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(stringResource(label), Modifier.width(72.dp), style = MaterialTheme.typography.labelMedium, color = c.onSurfaceVariant)
                Text(value, Modifier.weight(1f).padding(end = Space.s), style = MaterialTheme.typography.bodySmall, fontFamily = androidx.compose.ui.text.font.FontFamily.Monospace)
                if (copyLabel != null) {
                    val name = stringResource(copyLabel)
                    IconButton({ copy(value, false) }, Modifier.size(40.dp)) { Icon(Icons.Outlined.ContentCopy, name, Modifier.size(18.dp), tint = c.primary) }
                }
            }
        }
        line(R.string.project_record_type, record.type, null)
        line(R.string.ui_name, record.name, R.string.project_copy_name)
        line(R.string.project_record_value, record.value, R.string.project_copy_value)
    }
}

@Composable private fun AddDomain(admin: ProjectAdmin, close: () -> Unit, added: (Domain) -> Unit) {
    var text by rememberSaveable { mutableStateOf("") }
    val action = rememberAction()
    val invalid = stringResource(R.string.project_domain_invalid)
    var rejected by remember { mutableStateOf(false) }
    val add = {
        val name = DomainName.normalize(text)
        if (!DomainName.isValid(name)) rejected = true
        else action.run { added(admin.addDomain(name)) }
    }
    Sheet(stringResource(R.string.project_add_domain), close, dismissible = !action.busy) {
        SheetBody(bottom = {
            PrimaryButton(stringResource(R.string.project_add), enabled = text.isNotBlank(), busy = action.busy) { add() }
        }) {
            Field(text, { text = it; rejected = false; action.error = null }, stringResource(R.string.project_domain),
                placeholder = "www.example.com", hint = stringResource(R.string.project_add_domain_hint),
                error = if (rejected) invalid else action.error?.string(), enabled = !action.busy,
                keyboard = KeyboardOptions(keyboardType = KeyboardType.Uri, imeAction = ImeAction.Done, autoCorrectEnabled = false),
                actions = KeyboardActions(onDone = { add() }))
        }
    }
}
