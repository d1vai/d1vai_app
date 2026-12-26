package ai.d1v.android.remote

import ai.d1v.android.R
import ai.d1v.android.ui.*
import android.app.Activity
import android.app.KeyguardManager
import android.content.ActivityNotFoundException
import android.content.Context
import android.os.SystemClock
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp

/** "kimi-k2.6 · Medium". */
@Composable internal fun modelTitle(catalog: ModelCatalog?, choice: ModelChoice?): String {
    val name = choice?.model?.ifEmpty { null } ?: catalog?.default?.model?.ifEmpty { null } ?: return stringResource(R.string.remote_default_model)
    val info = catalog?.info(choice) ?: return name.substringAfterLast('/')
    val effort = choice?.effort
    return if (effort == null || !info.effort) info.name else info.name + " · " + stringResource(effortLabel(effort))
}
private fun effortLabel(effort: String) = when (effort) {
    "low" -> R.string.remote_effort_low
    "high" -> R.string.remote_effort_high
    else -> R.string.remote_effort_medium
}

@Composable internal fun Selected(on: Boolean) {
    Icon(Icons.Rounded.Check, null, Modifier.size(20.dp).alpha(if (on) 1f else 0f).semantics { selected = on }, tint = MaterialTheme.colorScheme.primary)
}

/** The computer's models by provider, with search and reasoning effort. */
@Composable internal fun ModelSheet(catalog: ModelCatalog?, choice: ModelChoice?, disabledReason: Int?, close: () -> Unit, pick: (ModelChoice) -> Unit) {
    var query by remember { mutableStateOf("") }
    Sheet(stringResource(R.string.remote_model), close) {
        if (catalog == null) { Progress(R.string.remote_loading_models); Spacer(Modifier.height(Space.xxl)); return@Sheet }
        val providers = catalog.filtered(query)
        SearchField(query, { query = it }, stringResource(R.string.remote_search_models), Modifier.padding(horizontal = Space.l))
        LazyColumn(Modifier.weight(1f, fill = false), contentPadding = PaddingValues(Space.l), verticalArrangement = Arrangement.spacedBy(Space.s)) {
            disabledReason?.let { item { Hint(stringResource(it)) } }
            if (catalog.info(choice)?.effort == true && query.isEmpty() && disabledReason == null) item {
                Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
                    SectionLabel(stringResource(R.string.remote_effort))
                    Segmented(RemoteController.EFFORTS.map { it to stringResource(effortLabel(it)) }, choice?.effort.orEmpty()) { effort ->
                        choice?.let { pick(it.copy(effort = effort)) }
                    }
                }
            }
            providers.forEach { provider ->
                item(provider.id + ":label") { SectionLabel(provider.name, Modifier.padding(top = Space.s)) }
                item(provider.id + ":models") {
                    Card {
                        val enabled = provider.available && disabledReason == null
                        provider.models.forEachIndexed { index, model ->
                            if (index > 0) RowDivider()
                            val current = choice?.provider == provider.id && choice.model == model.id
                            ListRow(model.name, enabled = enabled, onClick = {
                                pick(ModelChoice(provider.id, model.id, choice?.effort.takeIf { model.effort }))
                                if (!model.effort) close()
                            }, trailing = {
                                if (model.free) StatusPill(stringResource(R.string.remote_free), Tone.Success)
                                Selected(current)
                            })
                        }
                    }
                }
                if (!provider.available) item(provider.id + ":why") {
                    Text(provider.reason.ifEmpty { stringResource(R.string.remote_unavailable) }, Modifier.padding(horizontal = Space.l),
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            if (providers.isEmpty()) item { EmptyState(Icons.Rounded.Search, stringResource(R.string.remote_no_models)) }
        }
    }
}

/**
 * The permission modes. Those not allowed stay visible, with why. Bypass Permissions asks for the
 * device's owner every time, then for a confirmation; an approval is never remembered.
 */
@Composable internal fun PermissionSheet(current: String, computer: String, reason: (String) -> Int?, close: () -> Unit,
    pick: (preset: String, ownerConfirmed: Boolean) -> Unit) {
    val context = LocalContext.current
    var asked by remember { mutableLongStateOf(0L) }
    var confirmedAt by remember { mutableLongStateOf(0L) }
    var confirming by remember { mutableStateOf(false) }
    var noLock by remember { mutableStateOf(false) }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        val at = asked; asked = 0
        if (result.resultCode == Activity.RESULT_OK && at > 0 && SystemClock.elapsedRealtime() - at <= 90_000) {
            confirmedAt = SystemClock.elapsedRealtime(); confirming = true
        }
    }
    val title = stringResource(R.string.remote_auth_title)
    val prompt = stringResource(R.string.remote_auth_prompt)
    fun choose(preset: String) {
        if (preset == current) return close()
        if (preset != "full_access") { pick(preset, false); return close() }
        val manager = context.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
        @Suppress("DEPRECATION")
        val intent = if (manager?.isDeviceSecure == true) manager.createConfirmDeviceCredentialIntent(title, prompt) else null
        if (intent == null) { noLock = true; return }
        asked = SystemClock.elapsedRealtime()
        try { launcher.launch(intent) } catch (_: ActivityNotFoundException) { asked = 0; noLock = true }
    }
    Sheet(stringResource(R.string.remote_permission_mode), close) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = Space.l).padding(bottom = Space.xl)) {
            Card {
                presets.forEachIndexed { index, preset ->
                    if (index > 0) RowDivider(IconRowInset)
                    PermissionRow(preset, preset == current, reason(preset)) { choose(preset) }
                }
            }
        }
    }
    if (confirming) BypassConfirm(computer, close = { confirming = false; confirmedAt = 0 }) {
        val at = confirmedAt; confirmedAt = 0; confirming = false
        if (at > 0 && SystemClock.elapsedRealtime() - at <= 60_000 && reason("full_access") == null) { pick("full_access", true); close() }
    }
    if (noLock) AlertDialog({ noLock = false }, containerColor = MaterialTheme.colorScheme.surfaceContainerLowest,
        title = { Text(stringResource(R.string.remote_lock), style = MaterialTheme.typography.titleLarge) },
        text = { Text(stringResource(R.string.remote_set_pin)) },
        confirmButton = { TextButton({ noLock = false }) { Text(stringResource(R.string.remote_ok)) } })
}

@Composable internal fun BypassConfirm(computer: String, close: () -> Unit, confirm: () -> Unit) =
    Confirm(stringResource(R.string.remote_bypass_title), stringResource(R.string.remote_bypass_detail, computer),
        stringResource(R.string.remote_enable), danger = true, close = close, confirm = confirm)

@Composable private fun PermissionRow(preset: String, current: Boolean, reason: Int?, choose: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    val accent = if (preset == "full_access") Tone.Warning.colors().content else colors.primary
    val muted = colors.onSurfaceVariant
    Row(Modifier.fillMaxWidth().then(if (reason == null) Modifier.clickable(role = Role.RadioButton, onClick = choose) else Modifier)
        .padding(horizontal = Space.l, vertical = Space.m), horizontalArrangement = Arrangement.spacedBy(Space.m)) {
        Icon(presetIcon(preset), null, Modifier.size(24.dp), tint = if (reason != null) muted else accent)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Text(stringResource(presetLabel(preset)), style = MaterialTheme.typography.bodyLarge,
                color = if (reason != null) muted else if (preset == "full_access") accent else colors.onSurface)
            Text(stringResource(presetDetail(preset)), style = MaterialTheme.typography.bodySmall, color = muted)
            reason?.let { Hint(stringResource(it)) }
        }
        Selected(current)
    }
}
