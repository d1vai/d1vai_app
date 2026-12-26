package ai.d1v.android.ui

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import ai.d1v.android.R
import ai.d1v.android.data.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/** The draft, saved per project so it survives leaving the chat and restarting the app. */
@Stable internal class ComposerState(initial: String, private val save: (String) -> Unit) {
    private var text by mutableStateOf(initial)
    var draft: String
        get() = text
        set(value) { text = value; save(value) }
    /** Empties the field while its prompt is being submitted; the saved draft stays until [accepted]. */
    fun take() { text = "" }
    fun accepted() { save(text) }
}

@Composable internal fun ChatComposer(
    api: WorkspaceApi, service: ChatService, hold: ChatHold, state: Conversation, composer: ComposerState,
    exhausted: Boolean, sent: () -> Unit,
) {
    val shell = LocalShell.current
    val context = LocalContext.current
    val resolver = context.contentResolver
    val focus = LocalFocusManager.current
    val scope = rememberCoroutineScope()
    val prefs = remember(context) { ChatPrefs(context) }
    var engine by remember { mutableStateOf(prefs.engine) }
    var remembered by remember { mutableStateOf(prefs.model) }
    val config = rememberLoadable("chat-models") { service.models() }
    val model = config.value?.selected(remembered)
    var choosing by rememberSaveable { mutableStateOf(false) }
    var picking by remember { mutableStateOf(false) }
    var imageError by remember { mutableStateOf(false) }
    var modelError by remember { mutableStateOf<String?>(null) }
    val requestFailed = stringResource(R.string.ui_error_request)
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.GetMultipleContents()) { uris ->
        if (uris.isEmpty()) return@rememberLauncherForActivityResult
        picking = true; imageError = false
        scope.launch {
            try {
                uris.take(ChatImage.MAX_COUNT - hold.images.size).forEach {
                    try { hold.images.add(ChatImage.read(resolver, it)) }
                    catch (e: CancellationException) { throw e }
                    catch (_: Exception) { imageError = true }
                }
            } finally { picking = false }
        }
    }
    val images = hold.images
    val controller = hold.controller
    val busy = state.active != null || state.sending
    val filled = composer.draft.isNotBlank() || images.isNotEmpty()
    val canSend = filled && !picking && !state.loading && !state.interrupted && !exhausted
    val dictation = rememberDictation(composer, { composer.draft }) { composer.draft = it }
    SideEffect { controller.choose(engine, model?.id) }

    fun send() {
        if (!canSend) return
        val text = composer.draft
        val chosen = images.toList()
        if (busy) {
            if (controller.queue(text, chosen)) { composer.draft = ""; images.clear() }
            return
        }
        val upload = api as? ImageUploadApi
        val preparation: (suspend (String) -> String)? = if (chosen.isEmpty() || upload == null) null
            else ({ prompt -> ChatImage.prompt(prompt, chosen, upload) })
        focus.clearFocus()
        controller.send(text, engine, model?.id, preparation, rejected = {
            // Back into the composer, unless something new was typed there meanwhile.
            if (composer.draft.isEmpty() && images.isEmpty()) { composer.draft = text; images.addAll(chosen) }
            else controller.keep(text, chosen)
        }) { composer.accepted() }
        if (controller.state.value.pending != null || controller.state.value.active != null) { composer.take(); images.clear() }
        sent()
    }

    // A short window (landscape with the keyboard up) keeps the transcript and both buttons on screen.
    val configuration = LocalConfiguration.current
    val lines = if (configuration.screenHeightDp < 480) 2 else 6
    Readable {
        Column(Modifier.fillMaxWidth().heightIn(max = (configuration.screenHeightDp * 0.6f).dp).verticalScroll(rememberScrollState())
            .padding(start = Space.m, end = Space.m, top = Space.xs, bottom = Space.s), verticalArrangement = Arrangement.spacedBy(Space.s)) {
            if (exhausted) LimitCard { shell.nav.push("account/plan") }
            // With nothing loaded the transcript area shows the failure itself.
            if (state.error != 0 && !(state.interrupted && state.rows.isEmpty()))
                Banner(state.notice ?: stringResource(state.error), Tone.Danger,
                    action = if (state.interrupted) stringResource(R.string.chat_reconnect) else null, onAction = controller::refresh)
            modelError?.let { Banner(it, Tone.Danger) }
            if (imageError) Banner(stringResource(R.string.ui_invalid_image), Tone.Danger)
            if (state.queue.isNotEmpty()) QueueList(state, busy, exhausted, controller::resume, controller::unqueue,
                canEdit = { images.size + it.images.size <= ChatImage.MAX_COUNT }) { item ->
                controller.unqueue(item.id)?.let {
                    composer.draft = listOf(composer.draft, it.text).filter(String::isNotBlank).joinToString("\n")
                    images.addAll(it.images)
                }
            }
            when (state.handoff) {
                "dropped" -> R.string.chat_dropped
                "condensed" -> R.string.chat_condensed
                "carried" -> R.string.chat_carried
                else -> null
            }?.let {
                Text(stringResource(it), Modifier.padding(horizontal = Space.s), style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Surface(Modifier.fillMaxWidth(), RoundedCornerShape(22.dp), MaterialTheme.colorScheme.surfaceContainerLowest) {
                Column(Modifier.padding(horizontal = Space.xs)) {
                    if (images.isNotEmpty()) Row(Modifier.horizontalScroll(rememberScrollState()).padding(start = Space.s, top = Space.s),
                        horizontalArrangement = Arrangement.spacedBy(Space.xs)) {
                        images.forEach { image -> Thumbnail(image, true) { images.remove(image) } }
                    }
                    DraftField(composer.draft, { composer.draft = it }, !exhausted,
                        stringResource(when {
                            exhausted -> R.string.chat_placeholder_paused
                            dictation?.listening == true -> R.string.voice_listening
                            else -> R.string.chat_placeholder
                        }), lines)
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        if (api is ImageUploadApi) IconAction(Icons.Rounded.Add, stringResource(R.string.chat_add_image),
                            enabled = !picking && !exhausted && images.size < ChatImage.MAX_COUNT,
                            tint = MaterialTheme.colorScheme.primary) { picker.launch("image/*") }
                        Box(Modifier.weight(1f)) {
                            ModelChip(engine, model, !exhausted) { choosing = true }
                        }
                        if (dictation != null) MicButton(dictation, enabled = !exhausted)
                        when {
                            // While the agent is busy a typed prompt is queued; an empty field leaves Stop.
                            busy && filled -> RoundAction(Icons.Rounded.ArrowUpward, stringResource(R.string.chat_queue_add), canSend,
                                MaterialTheme.colorScheme.primary, ::send)
                            state.active != null -> RoundAction(Icons.Rounded.Stop, stringResource(R.string.chat_stop), !state.sending,
                                MaterialTheme.colorScheme.onSurface, controller::stop)
                            state.sending -> Box(Modifier.size(48.dp), contentAlignment = Alignment.Center) {
                                CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                            }
                            else -> RoundAction(Icons.Rounded.ArrowUpward, stringResource(R.string.chat_send), canSend,
                                MaterialTheme.colorScheme.primary, ::send)
                        }
                    }
                }
            }
        }
    }

    if (choosing) ModelSheet(config, engine, model,
        chooseEngine = { engine = it; prefs.engine = it },
        chooseModel = { chosen ->
            choosing = false
            val previous = model?.id
            if (chosen.id != previous) {
                remembered = chosen.id; prefs.model = chosen.id; modelError = null
                scope.launch {
                    try { service.setModel(chosen.id) }
                    catch (e: CancellationException) { throw e }
                    catch (e: Exception) {
                        remembered = previous; prefs.model = previous
                        modelError = (e as? ApiFailure)?.message ?: requestFailed
                    }
                }
            }
        }, close = { choosing = false })
}

/** Prompts waiting for the current run to finish, or for the user's word after something went wrong. */
@Composable private fun QueueList(state: Conversation, busy: Boolean, exhausted: Boolean, resume: () -> Unit, remove: (Long) -> Unit,
    canEdit: (Queued) -> Boolean, edit: (Queued) -> Unit) {
    val c = MaterialTheme.colorScheme
    val waiting = busy && !state.held
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(Modifier.fillMaxWidth().heightIn(min = 32.dp).padding(start = Space.s), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Icon(Icons.Rounded.Schedule, null, Modifier.size(14.dp), tint = c.onSurfaceVariant)
            Text(stringResource(if (waiting) R.string.chat_queue_waiting else R.string.chat_queue_paused), Modifier.weight(1f),
                style = MaterialTheme.typography.labelMedium, color = c.onSurfaceVariant)
            if (!waiting) TextButton(resume, enabled = !state.interrupted && !exhausted && !state.loading,
                contentPadding = PaddingValues(horizontal = Space.m), modifier = Modifier.heightIn(min = 32.dp)) {
                Text(stringResource(R.string.chat_queue_send), style = MaterialTheme.typography.labelLarge)
            }
        }
        Column(Modifier.heightIn(max = 156.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            state.queue.forEach { item ->
                key(item.id) {
                    Row(Modifier.fillMaxWidth().background(c.surfaceContainer, MaterialTheme.shapes.medium).padding(start = Space.m),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                        if (item.images.isNotEmpty()) Icon(Icons.Outlined.Image,
                            pluralStringResource(R.plurals.chat_queue_images, item.images.size, item.images.size),
                            Modifier.size(16.dp), tint = c.onSurfaceVariant)
                        Text(item.text.ifEmpty { "—" }, Modifier.weight(1f).padding(vertical = Space.s),
                            style = MaterialTheme.typography.bodyMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
                        Row {
                            IconButton({ edit(item) }, enabled = canEdit(item)) {
                                Icon(Icons.Outlined.Edit, stringResource(R.string.chat_queue_edit), Modifier.size(18.dp))
                            }
                            IconButton({ remove(item.id) }) {
                                Icon(Icons.Rounded.Close, stringResource(R.string.chat_queue_remove), Modifier.size(18.dp))
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable private fun DraftField(value: String, onChange: (String) -> Unit, enabled: Boolean, placeholder: String, maxLines: Int) {
    val c = MaterialTheme.colorScheme
    BasicTextField(value, onChange, Modifier.fillMaxWidth().testTag("composer").semantics { contentDescription = placeholder }, enabled = enabled,
        textStyle = MaterialTheme.typography.bodyLarge.copy(color = if (enabled) c.onSurface else c.onSurfaceVariant),
        cursorBrush = SolidColor(c.primary), maxLines = maxLines,
        decorationBox = { inner ->
            Box(Modifier.padding(start = Space.m, end = Space.m, top = 14.dp, bottom = Space.xs)) {
                if (value.isEmpty()) Text(placeholder, style = MaterialTheme.typography.bodyLarge, color = c.outline)
                inner()
            }
        })
}

@Composable private fun RoundAction(icon: ImageVector, label: String, enabled: Boolean, color: androidx.compose.ui.graphics.Color, onClick: () -> Unit) {
    val c = MaterialTheme.colorScheme
    IconButton(onClick, Modifier.size(48.dp), enabled = enabled) {
        Box(Modifier.size(34.dp).background(if (enabled) color else c.surfaceContainerHigh, CircleShape), contentAlignment = Alignment.Center) {
            Icon(icon, label, Modifier.size(20.dp), tint = if (!enabled) c.outline else if (color == c.primary) c.onPrimary else c.surface)
        }
    }
}

private fun engineIcon(engine: String) = if (engine == "claude") Icons.Outlined.Bolt else Icons.Outlined.Psychology
@Composable private fun engineName(engine: String) = stringResource(if (engine == "claude") R.string.chat_fast else R.string.chat_deep)

@Composable private fun ModelChip(engine: String, model: ChatModel?, enabled: Boolean, onClick: () -> Unit) {
    val c = MaterialTheme.colorScheme
    val label = stringResource(R.string.chat_model_and_mode)
    Row(Modifier.clip(CircleShape).clickable(enabled, onClickLabel = label, role = Role.Button, onClick = onClick)
        .heightIn(min = 40.dp).padding(horizontal = Space.s), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Space.xs)) {
        Icon(engineIcon(engine), engineName(engine), Modifier.size(16.dp), tint = c.onSurfaceVariant)
        Text(model?.displayName ?: engineName(engine), Modifier.weight(1f, fill = false), style = MaterialTheme.typography.bodySmall,
            color = c.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Icon(Icons.Rounded.UnfoldMore, null, Modifier.size(14.dp), tint = c.outline)
    }
}

@Composable private fun Thumbnail(image: ChatImage, enabled: Boolean, remove: () -> Unit) {
    val bitmap = remember(image) { image.thumbnail()?.asImageBitmap() }
    val c = MaterialTheme.colorScheme
    val attached = stringResource(R.string.chat_attached_image)
    Box(Modifier.size(68.dp)) {
        Box(Modifier.align(Alignment.BottomStart).size(60.dp).clip(MaterialTheme.shapes.small).background(c.surfaceContainer)
            .semantics { contentDescription = attached }, contentAlignment = Alignment.Center) {
            if (bitmap != null) Image(bitmap, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
            else Icon(Icons.Outlined.Image, null, tint = c.outline)
        }
        // The touch target is larger than the badge it draws.
        Box(Modifier.align(Alignment.TopEnd).size(28.dp).clip(CircleShape).clickable(enabled, role = Role.Button, onClick = remove),
            contentAlignment = Alignment.Center) {
            Box(Modifier.size(20.dp).background(c.inverseSurface, CircleShape), contentAlignment = Alignment.Center) {
                Icon(Icons.Rounded.Close, stringResource(R.string.chat_remove_image), Modifier.size(14.dp), tint = c.inverseOnSurface)
            }
        }
    }
}

@Composable private fun LimitCard(plans: () -> Unit) {
    val t = Tone.Warning.colors()
    Column(Modifier.fillMaxWidth().background(t.container, MaterialTheme.shapes.medium).padding(Space.m), verticalArrangement = Arrangement.spacedBy(Space.s)) {
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Icon(Icons.Rounded.HourglassBottom, null, Modifier.size(20.dp), tint = t.content)
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(stringResource(R.string.chat_hours_title), style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.SemiBold))
                Text(stringResource(R.string.chat_hours_body), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        SmallButton(stringResource(R.string.chat_view_plans), Modifier.padding(start = 30.dp), prominent = true, onClick = plans)
    }
}

@Composable private fun ModelSheet(config: Loadable<ModelConfig>, engine: String, selected: ChatModel?,
    chooseEngine: (String) -> Unit, chooseModel: (ChatModel) -> Unit, close: () -> Unit) {
    var query by remember { mutableStateOf("") }
    LaunchedEffect(Unit) { if (config.value?.models.isNullOrEmpty() && !config.loading) config.reload() }
    Sheet(stringResource(R.string.chat_model_and_mode), close) {
        Column(Modifier.padding(horizontal = Space.l), verticalArrangement = Arrangement.spacedBy(Space.m)) {
            Segmented(listOf("claude" to stringResource(R.string.chat_fast), "codex" to stringResource(R.string.chat_deep)), engine, onSelect = chooseEngine)
            SearchField(query, { query = it }, stringResource(R.string.chat_search_models))
        }
        val value = config.value
        when {
            value == null && config.loading -> Progress()
            value == null -> FailedState(config.error, config::reload)
            else -> {
                val shown = value.models.filter { it.displayName.contains(query.trim(), true) || it.id.contains(query.trim(), true) }
                if (shown.isEmpty()) Text(stringResource(R.string.chat_no_models), Modifier.fillMaxWidth().padding(Space.xl),
                    style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
                else LazyColumn(Modifier.weight(1f, fill = false), contentPadding = PaddingValues(Space.l)) {
                    itemsIndexed(shown, key = { _, m -> m.id }) { index, m ->
                        val top = if (index == 0) 16.dp else 0.dp
                        val bottom = if (index == shown.lastIndex) 16.dp else 0.dp
                        Column(Modifier.clip(RoundedCornerShape(top, top, bottom, bottom)).background(MaterialTheme.colorScheme.surfaceContainerLowest)) {
                            if (index > 0) RowDivider()
                            ModelRow(m, m.id == selected?.id) { chooseModel(m) }
                        }
                    }
                }
            }
        }
        Spacer(Modifier.navigationBarsPadding().height(Space.s))
    }
}

@Composable private fun ModelRow(model: ChatModel, selected: Boolean, choose: () -> Unit) {
    ListRow(model.displayName, subtitle = model.summary.ifBlank { null }, subtitleLines = 1, trailing = {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s)) {
            if (model.free) StatusPill(stringResource(R.string.chat_free), Tone.Success)
            Box(Modifier.size(22.dp)) {
                if (selected) Icon(Icons.Rounded.Check, stringResource(R.string.chat_selected), tint = MaterialTheme.colorScheme.primary)
            }
        }
    }, onClick = choose)
}

/** First run: what the chat is for, and prompts that fill the composer. */
@Composable internal fun ChatEmpty(name: String, enabled: Boolean, choose: (String) -> Unit) {
    val suggestions = listOf(
        Triple(Icons.Outlined.Brush, R.string.chat_s_restyle, R.string.chat_s_restyle_prompt),
        Triple(Icons.Outlined.PersonAddAlt, R.string.chat_s_sign_in, R.string.chat_s_sign_in_prompt),
        Triple(Icons.Outlined.BugReport, R.string.chat_s_fix, R.string.chat_s_fix_prompt),
        Triple(Icons.Outlined.Map, R.string.chat_s_explain, R.string.chat_s_explain_prompt),
    ).map { (icon, title, prompt) -> Triple(icon, stringResource(title), stringResource(prompt)) }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val columns = if (maxWidth >= 560.dp) 2 else 1
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = Space.l, vertical = Space.xl),
            horizontalAlignment = Alignment.CenterHorizontally) {
            Column(Modifier.widthIn(max = 560.dp).fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(Space.s)) {
                Icon(Icons.Rounded.AutoAwesome, null, Modifier.size(38.dp), tint = MaterialTheme.colorScheme.primary)
                Text(stringResource(R.string.chat_empty_title), Modifier.padding(top = Space.xs), style = MaterialTheme.typography.titleLarge,
                    textAlign = TextAlign.Center)
                Text(stringResource(R.string.chat_empty_body, name.ifBlank { stringResource(R.string.chat_this_project) }),
                    Modifier.padding(horizontal = Space.s), style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
                Spacer(Modifier.height(Space.m))
                suggestions.chunked(columns).forEach { row ->
                    Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min), horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                        row.forEach { (icon, title, prompt) ->
                            Card(Modifier.weight(1f).fillMaxHeight(), onClick = if (enabled) ({ choose(prompt) }) else null) {
                                Row(Modifier.padding(Space.m), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                    Icon(icon, null, Modifier.size(20.dp), tint = MaterialTheme.colorScheme.primary)
                                    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                        Text(title, style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.SemiBold))
                                        Text(prompt, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                                            maxLines = 2, overflow = TextOverflow.Ellipsis)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
