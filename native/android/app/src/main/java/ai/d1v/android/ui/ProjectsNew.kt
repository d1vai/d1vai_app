package ai.d1v.android.ui

import ai.d1v.android.R
import ai.d1v.android.data.ApiFailure
import ai.d1v.android.data.CreatedProject
import ai.d1v.android.data.ProjectsCatalog
import ai.d1v.android.data.Template
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Dashboard
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.Groups
import androidx.compose.material.icons.rounded.NorthWest
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/**
 * One creation. It runs for minutes, so it belongs to the screen's back stack entry and goes on while
 * another tab is shown.
 */
@Stable internal class ProjectCreation(private val catalog: ProjectsCatalog, private val scope: CoroutineScope) {
    var busy by mutableStateOf(false); private set
    var error by mutableStateOf<ErrorText?>(null); private set
    /** True: hours used up, false: too many projects, null: no limit hit. */
    var limit by mutableStateOf<Boolean?>(null)
    var created by mutableStateOf<CreatedProject?>(null); private set

    fun start(prompt: String, template: String?, organization: String?) {
        if (busy || created != null || prompt.trim().length < 3) return
        busy = true
        error = null
        scope.launch {
            try {
                created = catalog.create(prompt, template, organization)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                val code = (e as? ApiFailure)?.code
                if (code == 40301 || code == 40302) limit = code == 40302 else error = errorText(e)
            } finally {
                busy = false
            }
        }
    }
}

/** The template picked for the new project screen; the gallery writes it into that screen's entry. */
internal const val PickedTemplate = "projects.template"

@Suppress("UNCHECKED_CAST")
@Composable internal fun NewProjectScreen(initialTemplate: String) {
    val shell = LocalShell.current
    val entry = LocalEntry.current
    val here = rememberCoroutineScope()
    val catalog = remember(shell.api) { ProjectsCatalog(shell.api) }
    val creation = remember(entry) {
        entry?.kept?.getOrPut("projects.creation") { ProjectCreation(catalog, entry.scope) } as ProjectCreation?
            ?: ProjectCreation(catalog, here)
    }
    var prompt by rememberSaveable { mutableStateOf("") }
    var template by rememberSaveable { mutableStateOf(initialTemplate) }
    var organization by rememberSaveable { mutableStateOf(shell.organizationId) }
    val picked = remember(entry) {
        entry?.kept?.getOrPut(PickedTemplate) { mutableStateOf<String?>(null) } as MutableState<String?>?
    }
    LaunchedEffect(picked?.value) { picked?.value?.let { template = it; picked.value = null } }
    // Names for the two rows. Both are optional.
    val templates = rememberLoadable("templates") { optional { catalog.templates() }.orEmpty() }
    val organizations = rememberLoadable("organizations") { optional { catalog.organizations() }.orEmpty() }

    LaunchedEffect(creation.created) {
        creation.created?.let {
            shell.nav.changed()
            shell.nav.replace(Route("chat", it.id, it.name))
        }
    }
    BackHandler(creation.busy) {}

    NewProjectContent(
        prompt = prompt, onPrompt = { prompt = it },
        template = templates.value?.firstOrNull { it.repo == template }, hasTemplate = template.isNotEmpty(),
        busy = creation.busy, error = creation.error,
        back = { if (!creation.busy) shell.nav.pop() },
        templates = { shell.nav.push("projects/templates", template) },
        github = { shell.nav.push("projects/github", organization.orEmpty()) },
        workspace = organizations.value?.takeIf { it.isNotEmpty() }?.let { list ->
            { OrganizationChip(list, organization, { organization = it }) }
        },
        create = { creation.start(prompt, template.ifEmpty { null }, organization) },
    )
    creation.limit?.let { hours ->
        PlanLimitSheet(hours, close = { creation.limit = null }) { creation.limit = null; shell.nav.push("account/pricing") }
    }
}

@Composable internal fun NewProjectContent(
    prompt: String, onPrompt: (String) -> Unit, template: Template?, hasTemplate: Boolean, busy: Boolean, error: ErrorText?,
    back: () -> Unit, templates: () -> Unit, github: () -> Unit, workspace: (@Composable () -> Unit)?, create: () -> Unit,
) {
    val c = MaterialTheme.colorScheme
    Page(stringResource(R.string.ui_new_project), back) {
        Readable(Modifier.weight(1f)) {
            Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = Space.l, vertical = Space.s),
                verticalArrangement = Arrangement.spacedBy(Space.m)) {
                Text(stringResource(R.string.projects_new_question), Modifier.padding(horizontal = Space.xs),
                    style = MaterialTheme.typography.headlineMedium)
                PromptField(prompt, onPrompt, !busy)
                Text(stringResource(R.string.projects_new_footer), Modifier.padding(horizontal = Space.xs),
                    style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant)
                Card(Modifier.padding(top = Space.s)) {
                    ListRow(stringResource(R.string.projects_template), icon = Icons.Outlined.Dashboard,
                        value = template?.name ?: if (hasTemplate) null else stringResource(R.string.projects_automatic),
                        enabled = !busy, onClick = templates)
                    RowDivider(IconRowInset)
                    ListRow(stringResource(R.string.projects_import_github), icon = Icons.Outlined.Download, enabled = !busy, onClick = github)
                    if (workspace != null) {
                        RowDivider(IconRowInset)
                        ListRow(stringResource(R.string.ui_organization), icon = Icons.Outlined.Groups, trailing = workspace)
                    }
                }
                Text(template?.summary?.ifBlank { null } ?: stringResource(R.string.projects_template_hint),
                    Modifier.padding(horizontal = Space.xs), style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant)
                if (prompt.isBlank()) {
                    SectionLabel(stringResource(R.string.projects_examples), Modifier.padding(top = Space.s))
                    Card {
                        listOf(R.string.projects_example_shop, R.string.projects_example_booking, R.string.projects_example_tracker)
                            .forEachIndexed { i, id ->
                                val example = stringResource(id)
                                if (i > 0) RowDivider()
                                Row(Modifier.fillMaxWidth().clickable(!busy, role = Role.Button) { onPrompt(example) }.heightIn(min = 48.dp)
                                    .padding(horizontal = Space.l, vertical = 10.dp), verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
                                    Text(example, Modifier.weight(1f).padding(end = Space.m), style = MaterialTheme.typography.bodyMedium)
                                    Icon(Icons.Rounded.NorthWest, null, Modifier.size(16.dp), tint = c.outline)
                                }
                            }
                    }
                }
            }
        }
        Readable {
            Column(Modifier.navigationBarsPadding().padding(horizontal = Space.l, vertical = Space.m),
                verticalArrangement = Arrangement.spacedBy(Space.s)) {
                if (error != null) Banner(error.text(), Tone.Danger)
                if (busy) {
                    Text(stringResource(R.string.projects_creating), style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant)
                }
                PrimaryButton(stringResource(R.string.projects_create), enabled = prompt.trim().length >= 3, busy = busy, onClick = create)
            }
        }
    }
}

@Composable private fun PromptField(value: String, onChange: (String) -> Unit, enabled: Boolean) {
    val c = MaterialTheme.colorScheme
    val label = stringResource(R.string.projects_prompt_label)
    Card {
        BasicTextField(value, onChange, Modifier.fillMaxWidth().semantics { contentDescription = label }, enabled = enabled,
            textStyle = MaterialTheme.typography.bodyLarge.copy(color = if (enabled) c.onSurface else c.onSurfaceVariant),
            cursorBrush = SolidColor(c.primary), minLines = 4, maxLines = 10,
            keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
            decorationBox = { inner ->
                Box(Modifier.padding(Space.l)) {
                    if (value.isEmpty()) Text(stringResource(R.string.projects_prompt_hint), style = MaterialTheme.typography.bodyLarge, color = c.outline)
                    inner()
                }
            })
    }
}
