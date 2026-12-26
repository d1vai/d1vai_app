package ai.d1v.android.ui

import android.content.Context
import android.graphics.BitmapFactory
import android.net.Uri
import android.provider.OpenableColumns
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.foundation.text.KeyboardOptions
import ai.d1v.android.R
import ai.d1v.android.data.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

internal class CommunityCoverImage(val bytes: ByteArray, val mime: String, val filename: String)

/** The form of one visit to the publish screen; it outlives a tab switch, as does a save in flight. */
@Stable internal class CommunityPublishForm(private val service: CommunityService, private val scope: CoroutineScope) {
    var projectId by mutableStateOf(""); private set
    var title by mutableStateOf("")
    var summary by mutableStateOf("")
    var visible by mutableStateOf(true)
    var cover by mutableStateOf<CommunityCoverImage?>(null)
        private set
    var existing by mutableStateOf<CommunityPost?>(null); private set
    var checking by mutableStateOf(false); private set
    var checkError by mutableStateOf<Exception?>(null); private set
    var saving by mutableStateOf(false); private set
    var saveError by mutableStateOf<Exception?>(null); private set
    var saved by mutableStateOf<CommunityPost?>(null); private set
    var done by mutableStateOf(false); private set
    private var uploaded: String? = null
    private var check: Job? = null
    private var name = ""
    private var description = ""

    val canSave get() = projectId.isNotEmpty() && !checking && checkError == null && !saving && title.trim().length >= 2
    /** A published post goes back to draft when visibility is switched off. */
    val unpublishes get() = !visible && existing?.published == true

    fun choose(id: String, name: String, description: String) {
        if (saving || id == projectId && checkError == null) return
        this.name = name; this.description = description
        projectId = id
        lookUp()
    }

    /** What the project already has in the community decides what the fields start with. */
    fun lookUp() {
        check?.cancel()
        existing = null; checkError = null; saveError = null; checking = true
        val id = projectId
        check = scope.launch {
            try {
                val post = service.projectPost(id)
                existing = post
                title = post?.title?.takeIf(String::isNotBlank) ?: name
                summary = post?.summary?.takeIf(String::isNotBlank) ?: description
                visible = post?.published ?: true
            } catch (e: CancellationException) { throw e } catch (e: Exception) { checkError = e }
            checking = false
        }
    }

    fun pick(image: CommunityCoverImage?) { if (!saving) { cover = image; uploaded = null; saveError = null } }

    fun save() {
        if (!canSave) return
        saving = true; saveError = null
        val id = projectId
        val heading = title.trim()
        val text = summary.trim()
        val image = cover
        val publish = visible
        val takeDown = unpublishes
        scope.launch {
            try {
                if (image != null && uploaded == null) uploaded = service.uploadCover(image.bytes, image.mime, image.filename)
                var post = service.upsert(id, heading, text, uploaded, publish)
                if (takeDown) {
                    val postId = post?.id ?: existing!!.id
                    service.setPublished(postId, false)
                    post = post?.copy(status = "draft")
                }
                saved = post; done = true
            } catch (e: CancellationException) { throw e } catch (e: Exception) { saveError = e }
            saving = false
        }
    }
}

/** Reads a picked image, or null when it is not one the server takes. */
private fun readCover(context: Context, uri: Uri): CommunityCoverImage? = runCatching {
    val mime = context.contentResolver.getType(uri).orEmpty()
    val bytes = context.contentResolver.openInputStream(uri)!!.use { input ->
        val out = java.io.ByteArrayOutputStream()
        val chunk = ByteArray(64 * 1024)
        while (out.size() <= ImageUpload.limit) { val n = input.read(chunk); if (n < 0) break; out.write(chunk, 0, n) }
        out.toByteArray()
    }
    val filename = context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
        if (it.moveToFirst()) it.getString(0) else null
    } ?: "cover"
    ImageUpload.prepare(bytes, mime, filename)
    CommunityCoverImage(bytes, mime, filename)
}.getOrNull()

private fun decode(bytes: ByteArray): ImageBitmap? = runCatching {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
    var sample = 1
    while (maxOf(bounds.outWidth, bounds.outHeight) / sample > 1600) sample *= 2
    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })?.asImageBitmap()
}.getOrNull()

@Composable internal fun CommunityPublishScreen(initialProject: String) {
    val store = communityStore()
    val shell = LocalShell.current
    val nav = shell.nav
    val entry = LocalEntry.current
    val context = LocalContext.current
    val here = rememberCoroutineScope()
    val form = remember(entry) {
        entry?.kept?.getOrPut("publish") { CommunityPublishForm(store.service, entry.scope) } as CommunityPublishForm?
            ?: CommunityPublishForm(store.service, here)
    }
    val projects = rememberLoadable(shell.organizationId) {
        shell.api.projects(shell.organizationId).filterNot { it.status.equals("archived", true) }
    }
    val list = projects.value
    val project = list?.firstOrNull { it.id == form.projectId }
    LaunchedEffect(list) {
        if (form.projectId.isEmpty()) list?.firstOrNull { it.id == initialProject }?.let { form.choose(it.id, it.name, it.summary) }
    }
    var choosing by remember { mutableStateOf(false) }
    var confirm by remember { mutableStateOf(false) }
    var badImage by remember { mutableStateOf(false) }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        if (uri != null) here.launch {
            val image = withContext(Dispatchers.IO) { readCover(context, uri) }
            badImage = image == null
            if (image != null) form.pick(image)
        }
    }
    val preview = remember(form.cover) { form.cover?.let { decode(it.bytes) } }

    val publishedText = stringResource(R.string.community_published)
    val savedText = stringResource(R.string.community_saved)
    LaunchedEffect(form.done) {
        if (!form.done) return@LaunchedEffect
        form.saved?.let(store::put)
        store.postFeed.invalidate()
        shell.say(if (form.visible) publishedText else savedText)
        nav.pop(changed = true)
    }
    BackHandler(form.saving) {}
    val action = stringResource(when {
        form.visible -> R.string.community_publish
        form.unpublishes -> R.string.community_unpublish
        else -> R.string.community_save_draft
    })

    Page(stringResource(R.string.community_share_project), { if (!form.saving) nav.pop() }) {
        when {
            list == null && projects.loading -> SkeletonRows(3)
            list == null -> FailedState(projects.error, projects::reload)
            list.isEmpty() -> EmptyState(Icons.Rounded.Inventory2, stringResource(R.string.community_no_projects),
                stringResource(R.string.community_no_projects_detail))
            else -> CommunityColumn {
                Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
                    Card {
                        ListRow(project?.name ?: stringResource(R.string.community_choose_project), subtitle = stringResource(R.string.community_project),
                            icon = Icons.Rounded.Inventory2, enabled = !form.saving) { choosing = true }
                    }
                    when {
                        form.checking -> Progress(R.string.community_checking)
                        form.checkError != null -> Banner(communityError(context, form.checkError!!), Tone.Danger,
                            action = stringResource(R.string.ui_retry), onAction = form::lookUp)
                        form.existing != null -> Banner(stringResource(if (form.existing!!.published) R.string.community_already_shared else R.string.community_has_draft))
                    }
                }
                Field(form.title, { form.title = it }, stringResource(R.string.community_title), enabled = !form.saving && !form.checking,
                    placeholder = stringResource(R.string.community_title_placeholder),
                    keyboard = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences))
                Field(form.summary, { form.summary = it }, stringResource(R.string.community_summary), enabled = !form.saving && !form.checking,
                    placeholder = stringResource(R.string.community_summary_placeholder), singleLine = false, minLines = 3,
                    keyboard = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences))
                Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
                    Card {
                        ListRow(stringResource(if (form.cover == null) R.string.community_add_cover else R.string.community_change_cover),
                            subtitle = stringResource(R.string.community_cover_hint), icon = Icons.Rounded.Image, enabled = !form.saving,
                            subtitleLines = 3, trailing = {
                                if (form.cover != null) IconAction(Icons.Rounded.Close, stringResource(R.string.ui_remove), enabled = !form.saving) { form.pick(null) }
                                else Chevron()
                            }) { picker.launch("image/*") }
                        RowDivider(IconRowInset)
                        SwitchRow(stringResource(R.string.community_visible), form.visible, stringResource(R.string.community_visible_hint),
                            Icons.Rounded.Public, enabled = !form.saving) { form.visible = it }
                    }
                    if (badImage) Banner(stringResource(R.string.ui_invalid_image), Tone.Danger)
                }
                if (project != null && form.title.isNotBlank()) Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
                    SectionLabel(R.string.community_preview)
                    val old = form.existing
                    CommunityPostCard(CommunityPost(old?.id ?: 0, old?.slug ?: project.id, form.title.trim(), form.summary.trim(),
                        coverUrl = old?.coverUrl, authorName = old?.authorName.orEmpty().ifEmpty { stringResource(R.string.community_you) },
                        likes = old?.likes ?: 0, status = if (form.visible) "published" else "draft"), like = {}, cover = preview)
                }
                form.saveError?.let { Banner(communityError(context, it), Tone.Danger) }
                PrimaryButton(action, enabled = form.canSave, busy = form.saving) {
                    if (form.visible || form.unpublishes) confirm = true else form.save()
                }
            }
        }
    }
    if (choosing) Sheet(stringResource(R.string.community_choose_project), { choosing = false }) {
        LazyColumn(contentPadding = PaddingValues(start = Space.l, end = Space.l, bottom = Space.xl)) {
            items(list.orEmpty(), key = { it.id }) { item ->
                ListRow(item.name, subtitle = item.summary, icon = Icons.Rounded.Inventory2, subtitleLines = 1,
                    trailing = { if (item.id == form.projectId) Icon(Icons.Rounded.Check, null, tint = MaterialTheme.colorScheme.primary) }) {
                    choosing = false
                    form.choose(item.id, item.name, item.summary)
                }
            }
        }
    }
    if (confirm) Confirm(
        stringResource(if (form.visible) R.string.community_publish_title else R.string.community_unpublish_title),
        stringResource(if (form.visible) R.string.community_publish_message else R.string.community_unpublish_message, form.title.trim()),
        action, danger = !form.visible, close = { confirm = false },
    ) { confirm = false; form.save() }
}
