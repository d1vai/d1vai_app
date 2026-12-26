package ai.d1v.android.ui

import android.graphics.BitmapFactory
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.FolderZip
import androidx.compose.material.icons.outlined.Image
import androidx.compose.material.icons.outlined.InsertDriveFile
import androidx.compose.material.icons.outlined.Movie
import androidx.compose.material.icons.outlined.PictureAsPdf
import androidx.compose.material.icons.outlined.Storage
import androidx.compose.material.icons.rounded.GraphicEq
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import ai.d1v.android.R
import ai.d1v.android.data.ProjectData
import ai.d1v.android.data.StorageStatus
import ai.d1v.android.data.StoredFile
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@Composable internal fun StorageScreen(projectId: String) {
    val service = rememberProjectData()
    ProjectGate(projectId, stringResource(R.string.data_storage)) { _, _ ->
        val status = rememberLoadable(projectId, "storage") { service.storageStatus(projectId) }
        val value = status.value
        when {
            value == null -> if (status.loading) SkeletonRows() else FailedState(status.error, status::reload)
            !value.ready -> {
                val action = rememberAction()
                Activation(Icons.Outlined.Storage, stringResource(R.string.data_storage_off), stringResource(R.string.data_storage_off_detail),
                    stringResource(R.string.data_setup_storage), action) {
                    action.run { service.enableStorage(projectId); status.reload() }
                }
            }
            else -> StorageBody(projectId, status)
        }
    }
}

@Composable private fun StorageBody(projectId: String, status: Loadable<StorageStatus>) {
    val service = rememberProjectData()
    val files = rememberLoadable(projectId, "files") { service.storageFiles(projectId) }
    var opened by remember { mutableStateOf<StoredFile?>(null) }
    var deleting by remember { mutableStateOf<StoredFile?>(null) }
    val action = rememberAction("delete")
    val say = LocalShell.current.say
    val deleted = stringResource(R.string.data_deleted)
    val locale = currentLocale()
    Refreshable(status) { s ->
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(Space.l), verticalArrangement = Arrangement.spacedBy(Space.m)) {
            action.problem?.let { item { Readable { ProblemBanner(it) } } }
            item { Readable { Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
                SectionLabel(R.string.data_status)
                Card {
                    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(horizontal = Space.l), verticalAlignment = Alignment.CenterVertically) {
                        Text(stringResource(R.string.data_storage), Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge)
                        if (s.writable) StatusPill(stringResource(R.string.data_ready), Tone.Success) else StatusPill(stringResource(R.string.data_read_only), Tone.Warning)
                    }
                    s.storedBytes?.let { RowDivider(); ValueRow(stringResource(R.string.data_stored), bytes(it)) }
                    s.downloadBytes?.let { RowDivider(); ValueRow(stringResource(R.string.data_downloaded), bytes(it)) }
                    if (s.writeOps != null && s.readOps != null) {
                        RowDivider()
                        ValueRow(stringResource(R.string.data_operations), "${compact(s.writeOps, locale)} / ${compact(s.readOps, locale)}")
                    }
                }
                s.issues.forEach { Banner(storageIssue(it), Tone.Warning) }
            } } }
            item { Readable { Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
                SectionLabel(R.string.data_recent_files)
                val list = files.value
                when {
                    list == null && files.loading -> Skeleton(Modifier.fillMaxWidth().height(120.dp))
                    list == null -> Banner(stringResource(files.error), Tone.Danger, action = stringResource(R.string.ui_retry), onAction = files::reload)
                    else -> Card {
                        if (list.isEmpty()) CardNote(stringResource(R.string.data_no_files))
                        list.forEachIndexed { i, file -> if (i > 0) RowDivider(IconRowInset); FileRow(file) { opened = file } }
                    }
                }
                Text(stringResource(R.string.data_recent_files_note), Modifier.padding(horizontal = Space.xs), style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
            } } }
            item { Readable { WebCard(stringResource(R.string.data_manage_files), stringResource(R.string.data_manage_files_detail), projectId, "storage") } }
        }
    }
    opened?.let { file ->
        FileSheet(projectId, file, service, close = { opened = null }) { opened = null; deleting = file }
    }
    deleting?.let { file ->
        Confirm(stringResource(R.string.data_delete_file_title, file.name), stringResource(R.string.data_delete_file_detail),
            stringResource(R.string.data_delete_file), danger = true, busy = action.busy, close = { deleting = null }) {
            deleting = null
            action.run {
                service.deleteFile(projectId, file.id)
                files.value = files.value?.filterNot { it.id == file.id }
                say(deleted)
            }
        }
    }
}

@Composable private fun FileRow(file: StoredFile, open: () -> Unit) {
    val details = listOfNotNull(file.size?.let { bytes(it) }, relativeTime(file.createdAt),
        if (file.visibility == "public") stringResource(R.string.data_public) else null).joinToString(" · ")
    ListRow(file.name, subtitle = details, icon = fileIcon(file.mime), onClick = open)
}

private fun fileIcon(mime: String): ImageVector {
    val type = mime.lowercase()
    return when {
        type.startsWith("image/") -> Icons.Outlined.Image
        type.startsWith("video/") -> Icons.Outlined.Movie
        type.startsWith("audio/") -> Icons.Rounded.GraphicEq
        "pdf" in type -> Icons.Outlined.PictureAsPdf
        "zip" in type || "tar" in type || "compressed" in type -> Icons.Outlined.FolderZip
        type.startsWith("text/") || "json" in type -> Icons.Outlined.Description
        else -> Icons.Outlined.InsertDriveFile
    }
}

@Composable private fun storageIssue(code: String): String = when (code) {
    "provider_disabled" -> stringResource(R.string.data_issue_disabled)
    "provider_unavailable" -> stringResource(R.string.data_issue_unavailable)
    "usage_unavailable" -> stringResource(R.string.data_issue_usage)
    "missing_binding", "missing_runtime_key" -> stringResource(R.string.data_issue_connection)
    "owner_wallet_empty" -> stringResource(R.string.data_issue_wallet_empty)
    "project_budget_exhausted" -> stringResource(R.string.data_issue_budget)
    "wallet_not_mirrored" -> stringResource(R.string.data_issue_billing)
    else -> stringResource(R.string.data_issue_other, code.replace('_', ' '))
}

/** A file's details, with an image preview and saving to the device where the client can read bytes. */
@Composable internal fun FileSheet(projectId: String, file: StoredFile, service: ProjectData, close: () -> Unit, delete: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val shell = LocalShell.current
    val saved = stringResource(R.string.data_saved)
    var content by remember(file.id) { mutableStateOf<ByteArray?>(null) }
    var problem by remember(file.id) { mutableStateOf<Problem?>(null) }
    var busy by remember(file.id) { mutableStateOf(false) }

    suspend fun read(): ByteArray = content ?: service.fileBytes(projectId, file.id).also { content = it }
    // Small images are shown at once.
    val preview = service.canDownload && file.isImage && (file.size ?: Long.MAX_VALUE) <= 12L * 1024 * 1024
    var picture by remember(file.id) { mutableStateOf<ImageBitmap?>(null) }
    var loadingPicture by remember(file.id) { mutableStateOf(preview) }
    LaunchedEffect(file.id) {
        if (preview) try {
            val data = read()
            picture = withContext(Dispatchers.Default) { decodeImage(data) }
        } catch (e: CancellationException) { throw e } catch (e: Exception) { problem = Problem.of(e) }
        loadingPicture = false
    }
    val save = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument(file.mime.ifEmpty { "application/octet-stream" })) { uri ->
        if (uri != null) scope.launch {
            busy = true
            problem = null
            try {
                val data = read()
                withContext(Dispatchers.IO) { checkNotNull(context.contentResolver.openOutputStream(uri)).use { it.write(data) } }
                shell.say(saved)
                close()
            } catch (e: CancellationException) { throw e } catch (e: Exception) { problem = Problem.of(e) }
            busy = false
        }
    }
    Sheet(file.name, close) {
        Column(Modifier.padding(horizontal = Space.l).padding(bottom = Space.xl), verticalArrangement = Arrangement.spacedBy(Space.m)) {
            picture?.let { Image(it, file.name, Modifier.fillMaxWidth().heightIn(max = 260.dp).clip(MaterialTheme.shapes.medium), contentScale = ContentScale.Fit) }
            if (loadingPicture) Progress(R.string.data_downloading)
            Card {
                file.size?.let { ValueRow(stringResource(R.string.data_size), bytes(it)); RowDivider() }
                if (file.mime.isNotEmpty()) { ValueRow(stringResource(R.string.data_type), file.mime); RowDivider() }
                relativeTime(file.createdAt)?.let { ValueRow(stringResource(R.string.data_uploaded), it); RowDivider() }
                ValueRow(stringResource(R.string.data_visibility), stringResource(if (file.visibility == "public") R.string.data_public else R.string.data_private))
            }
            ProblemBanner(problem)
            if (service.canDownload) PrimaryButton(stringResource(R.string.data_save_file), busy = busy) { save.launch(file.name.replace('/', '_')) }
            else SecondaryButton(stringResource(R.string.data_open_web)) { shell.openWeb(projectWebPage(projectId, "storage")) }
            TextButton(delete, Modifier.fillMaxWidth().heightIn(min = 48.dp), enabled = !busy) {
                Text(stringResource(R.string.data_delete_file), style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.error)
            }
        }
    }
}

private fun decodeImage(data: ByteArray): ImageBitmap? {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(data, 0, data.size, bounds)
    var sample = 1
    while (maxOf(bounds.outWidth, bounds.outHeight) / sample > 1600) sample *= 2
    return BitmapFactory.decodeByteArray(data, 0, data.size, BitmapFactory.Options().apply { inSampleSize = sample })?.asImageBitmap()
}
