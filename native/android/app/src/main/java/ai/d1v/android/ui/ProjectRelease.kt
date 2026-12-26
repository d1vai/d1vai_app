package ai.d1v.android.ui

import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import ai.d1v.android.R
import ai.d1v.android.data.EnvAction
import ai.d1v.android.data.Phase
import ai.d1v.android.data.Preflight
import ai.d1v.android.data.Release
import ai.d1v.android.data.ReleaseDraft
import ai.d1v.android.data.ReleaseVariable
import ai.d1v.android.data.StepState
import ai.d1v.android.data.hostOf

/**
 * A production release: the checks, the choices for data and variables, a confirmation, then live
 * progress. Closing it does not stop a release that is running.
 */
@Composable internal fun ReleaseSheet(run: ProjectRun, projectId: String, projectName: String, productionUrl: String?, close: () -> Unit) {
    Sheet(stringResource(R.string.project_release_to_production), close) {
        val release = run.release
        if (release != null) ReleaseProgress(run, release, projectId, productionUrl, close)
        else ReleaseChecks(run, projectId, projectName)
    }
}

@Composable private fun ColumnScope.ReleaseChecks(run: ProjectRun, projectId: String, projectName: String) {
    val admin = rememberAdmin(projectId)
    var checks by remember { mutableStateOf<Preflight?>(null) }
    // Production values typed here stay in memory only.
    var draft by remember { mutableStateOf(ReleaseDraft()) }
    var error by remember { mutableStateOf<Msg?>(null) }
    var attempt by remember { mutableIntStateOf(0) }
    var confirm by remember { mutableStateOf(false) }
    LaunchedEffect(attempt) {
        error = null
        try { admin.preflight().let { draft = ReleaseDraft.from(it); checks = it } }
        catch (e: Exception) { error = message(e) }
    }
    val value = checks
    if (value == null) {
        SheetBody {
            val failed = error
            if (failed == null) Progress(R.string.project_running_checks)
            else Banner(failed.string(), Tone.Danger, action = stringResource(R.string.ui_retry)) { attempt++ }
        }
        return
    }
    SheetBody(bottom = {
        if (draft.missingValues.isNotEmpty()) Text(stringResource(R.string.project_missing_values),
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        PrimaryButton(stringResource(R.string.project_release), enabled = draft.canSubmit, busy = run.submitting) { confirm = true }
    }) {
        Banner(stringResource(if (value.firstRelease) R.string.project_first_release else R.string.project_next_release), Tone.Info,
            icon = if (value.firstRelease) Icons.Rounded.AutoAwesome else Icons.Rounded.Sync)
        run.releaseError?.let { Banner(it.string(), Tone.Danger) }
        Card {
            ListRow(stringResource(R.string.project_dev_database), trailing = { DatabasePill(value.devDatabase) })
            RowDivider()
            ListRow(stringResource(R.string.project_prod_database), trailing = { DatabasePill(value.prodDatabase) })
        }
        if (value.mode == "legacy_shared") Banner(stringResource(R.string.project_shared_database), Tone.Warning)
        Card {
            SwitchRow(stringResource(R.string.project_copy_data), draft.copyData, stringResource(R.string.project_copy_data_hint),
                enabled = value.firstRelease && value.canCopyData) { draft = draft.copy(copyData = it) }
        }
        if (value.variables.isNotEmpty()) {
            SectionLabel(stringResource(R.string.project_prod_variables))
            value.variables.forEach { variable ->
                VariableChoice(variable, draft, { draft = draft.copy(actions = draft.actions + (variable.key to it)) },
                    { draft = draft.copy(values = draft.values + (variable.key to it)) })
            }
            Text(stringResource(R.string.project_prod_variables_hint), Modifier.padding(horizontal = Space.xs),
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (draft.needsReuseConfirmation) Card {
            SwitchRow(stringResource(R.string.project_reuse_title), draft.confirmedReuse, stringResource(R.string.project_reuse_confirm)) { draft = draft.copy(confirmedReuse = it) }
        }
    }
    if (confirm) Confirm(stringResource(R.string.project_release_confirm, projectName),
        stringResource(R.string.project_release_confirm_message), stringResource(R.string.project_release),
        close = { confirm = false }) { confirm = false; run.start(draft) }
}

@Composable private fun DatabasePill(raw: String) {
    val (label, tone) = when (raw) {
        "ready" -> R.string.project_ready to Tone.Success
        "provisioning" -> R.string.project_state_setting_up to Tone.Warning
        "failed" -> R.string.project_failed to Tone.Danger
        "not_created" -> R.string.project_created_on_release to Tone.Info
        "not_configured" -> R.string.project_not_set_up to Tone.Neutral
        "legacy_shared" -> R.string.project_shared to Tone.Warning
        else -> R.string.ui_unknown_status to Tone.Neutral
    }
    StatusPill(stringResource(label), tone)
}

private fun label(action: EnvAction) = when (action) {
    EnvAction.REUSE_DEV -> R.string.project_action_reuse_dev
    EnvAction.KEEP_PROD -> R.string.project_action_keep_prod
    EnvAction.SET_PROD -> R.string.project_action_set_prod
    EnvAction.OMIT -> R.string.project_action_omit
}

@Composable private fun VariableChoice(variable: ReleaseVariable, draft: ReleaseDraft, choose: (EnvAction) -> Unit, enter: (String) -> Unit) {
    val c = MaterialTheme.colorScheme
    val action = draft.actions[variable.key] ?: EnvAction.OMIT
    var open by remember { mutableStateOf(false) }
    Card {
        Column(Modifier.padding(Space.l), verticalArrangement = Arrangement.spacedBy(Space.s)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                Text(variable.key, Modifier.weight(1f, fill = false), style = MaterialTheme.typography.titleSmall, fontFamily = androidx.compose.ui.text.font.FontFamily.Monospace)
                if (variable.managed) StatusPill(stringResource(R.string.project_managed), Tone.Info, Icons.Rounded.Lock)
            }
            val about = listOfNotNull(variable.description, variable.preview).joinToString(" · ")
            if (about.isNotEmpty()) Text(about, style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant)
            Box {
                Surface({ open = true }, shape = MaterialTheme.shapes.small, color = c.surfaceContainer) {
                    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(horizontal = Space.m), verticalAlignment = Alignment.CenterVertically) {
                        Text(stringResource(label(action)), Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
                        Icon(Icons.Rounded.UnfoldMore, null, Modifier.size(20.dp), tint = c.onSurfaceVariant)
                    }
                }
                DropdownMenu(open, { open = false }, containerColor = c.surfaceContainerLowest) {
                    draft.choices(variable.key).forEach { choice ->
                        DropdownMenuItem({ Text(stringResource(label(choice))) }, { open = false; choose(choice) },
                            trailingIcon = { if (choice == action) Icon(Icons.Rounded.Check, null, tint = c.primary) })
                    }
                }
            }
            if (action == EnvAction.SET_PROD) Field(draft.values[variable.key].orEmpty(), enter, stringResource(R.string.project_prod_value),
                visual = if (variable.sensitive) PasswordVisualTransformation() else VisualTransformation.None)
        }
    }
}

private fun title(phase: Phase) = when (phase) {
    Phase.PREFLIGHT -> R.string.project_step_checks
    Phase.DATABASE -> R.string.project_step_database
    Phase.SCHEMA -> R.string.project_step_schema
    Phase.DATA -> R.string.project_copy_data
    Phase.MERGE -> R.string.project_step_merge
    Phase.ENVIRONMENT -> R.string.project_step_environment
    Phase.DEPLOY -> R.string.project_deploy
    Phase.VERIFY -> R.string.project_step_verify
    Phase.COMPLETED -> R.string.ui_done
}

/** The server's messages are English only, so known failures get the app's own wording. */
@Composable private fun failureText(release: Release): String = when (release.errorCode) {
    "schema_migration_required" -> stringResource(R.string.project_error_schema)
    "dev_commit_changed" -> stringResource(R.string.project_error_commit_changed)
    "vercel_deployment_timeout" -> stringResource(R.string.project_error_timeout)
    "vercel_deployment_error", "vercel_deployment_canceled" -> stringResource(R.string.project_error_build)
    "vercel_env_sync_failed" -> stringResource(R.string.project_error_env_sync)
    else -> release.errorMessage?.takeIf { it.isNotBlank() } ?: stringResource(R.string.ui_error_request)
}

@Composable private fun ColumnScope.ReleaseProgress(run: ProjectRun, release: Release, projectId: String, productionUrl: String?, close: () -> Unit) {
    val open = rememberLinkOpener()
    val shell = LocalShell.current
    val site = release.productionUrl ?: productionUrl
    SheetBody(bottom = {
        when {
            release.failed -> PrimaryButton(stringResource(R.string.ui_retry), busy = run.submitting) { run.retry() }
            release.succeeded -> {
                PrimaryButton(stringResource(R.string.ui_done)) { run.clear(); close() }
                if (site != null) SecondaryButton(hostOf(site), icon = Icons.Outlined.Public) { open(site) }
            }
            else -> SecondaryButton(stringResource(R.string.project_close), onClick = close)
        }
    }) {
        Card {
            val headline = if (release.active) R.string.project_releasing else if (release.succeeded) R.string.project_live else R.string.project_unfinished
            val detail = if (release.active) R.string.project_releasing_hint else if (release.succeeded) R.string.project_live_hint else R.string.project_unfinished_hint
            ListRow(stringResource(headline), subtitle = stringResource(detail), subtitleLines = 4, leading = {
                when {
                    release.active -> CircularProgressIndicator(Modifier.size(28.dp), strokeWidth = 3.dp)
                    release.succeeded -> Icon(Icons.Rounded.CheckCircle, null, Modifier.size(32.dp), tint = Tone.Success.colors().content)
                    else -> Icon(Icons.Rounded.Cancel, null, Modifier.size(32.dp), tint = MaterialTheme.colorScheme.error)
                }
            })
        }
        if (release.failed) {
            Banner(failureText(release), Tone.Danger)
            if (release.errorCode == "schema_migration_required") Card {
                ListRow(stringResource(R.string.project_review_database), subtitle = stringResource(R.string.project_review_database_hint),
                    icon = Icons.Outlined.Public, subtitleLines = 4) {
                    shell.openWeb("https://www.d1v.ai/project/${android.net.Uri.encode(projectId)}/database")
                }
            }
        }
        run.releaseError?.let { Banner(it.string(), Tone.Danger) }
        SectionLabel(stringResource(R.string.project_steps))
        Card {
            release.steps.forEach { step ->
                val state = release.stateOf(step)
                val stateName = stringResource(when (state) {
                    StepState.PENDING -> R.string.project_waiting
                    StepState.ACTIVE -> R.string.project_in_progress
                    StepState.DONE -> R.string.ui_done
                    StepState.FAILED -> R.string.project_failed
                })
                Row(Modifier.fillMaxWidth().heightIn(min = 44.dp).padding(horizontal = Space.l).semantics(mergeDescendants = true) { stateDescription = stateName },
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.m)) {
                    Box(Modifier.size(22.dp), contentAlignment = Alignment.Center) {
                        when (state) {
                            StepState.DONE -> Icon(Icons.Rounded.CheckCircle, null, tint = Tone.Success.colors().content)
                            StepState.ACTIVE -> CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                            StepState.FAILED -> Icon(Icons.Rounded.Cancel, null, tint = MaterialTheme.colorScheme.error)
                            StepState.PENDING -> Icon(Icons.Outlined.Circle, null, tint = MaterialTheme.colorScheme.outlineVariant)
                        }
                    }
                    Text(stringResource(title(step)), style = MaterialTheme.typography.bodyLarge,
                        color = if (state == StepState.PENDING) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.onSurface)
                }
            }
        }
    }
}
