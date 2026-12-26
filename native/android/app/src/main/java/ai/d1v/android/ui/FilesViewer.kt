package ai.d1v.android.ui

import ai.d1v.android.R
import ai.d1v.android.data.FileContent
import android.graphics.BitmapFactory
import android.util.Base64
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.DisableSelection
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.InsertDriveFile
import androidx.compose.material.icons.outlined.Lock
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.LineHeightStyle
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

@Composable internal fun FileViewScreen(projectId: String, path: String) {
    val shell = LocalShell.current
    val session = rememberFileSession(projectId)
    var discard by remember { mutableStateOf<(() -> Unit)?>(null) }
    LaunchedEffect(path) { if (session.path != path) session.open(path) }
    val back = {
        when {
            session.saving -> Unit
            session.dirty -> discard = { session.cancel() }
            session.editing -> session.cancel()
            else -> shell.nav.pop()
        }
    }
    BackHandler(session.editing) { back() }
    Page(path.substringAfterLast('/'), back, path.substringBeforeLast('/', "").ifEmpty { null },
        actions = { FileActions(session) { discard = { session.cancel() } } }) {
        FileViewer(session)
    }
    discard?.let { next -> DiscardChanges(close = { discard = null }) { discard = null; next() } }
}

/** The bar above the viewer when the tree is beside it. */
@Composable internal fun FilePaneHeader(session: FileSession) {
    val path = session.path ?: return
    var discard by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth().heightIn(min = 52.dp).padding(start = Space.l, end = Space.xs), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(path.substringAfterLast('/'), style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if ('/' in path) Text(path.substringBeforeLast('/'), style = MaterialTheme.typography.labelMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        FileActions(session) { discard = true }
    }
    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
    if (discard) DiscardChanges(close = { discard = false }) { discard = false; session.cancel() }
}

@Composable private fun RowScope.FileActions(session: FileSession, confirmDiscard: () -> Unit) {
    val shell = LocalShell.current
    val clipboard = LocalClipboardManager.current
    val copied = stringResource(R.string.ui_copied)
    val saved = stringResource(R.string.files_saved)
    val path = session.path.orEmpty()
    val content = session.content
    if (session.editing) {
        IconAction(Icons.Rounded.Close, stringResource(R.string.ui_cancel), enabled = !session.saving) {
            if (session.dirty) confirmDiscard() else session.cancel()
        }
        if (session.saving) Box(Modifier.size(48.dp), contentAlignment = Alignment.Center) {
            CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
        } else IconAction(Icons.Rounded.Check, stringResource(R.string.files_save), enabled = session.dirty, tint = MaterialTheme.colorScheme.primary) {
            session.save { shell.say(saved) }
        }
        return
    }
    // Clipboard entries are passed between processes and have a size limit.
    fun copy(text: String) { if (runCatching { clipboard.setText(AnnotatedString(text)) }.isSuccess) shell.say(copied) }
    if (content != null && !content.isBinary && !content.isBase64 && content.content.length <= 200_000)
        IconAction(Icons.Rounded.ContentCopy, stringResource(R.string.files_copy_content)) { copy(content.content) }
    if (content?.editable == true) IconAction(Icons.Rounded.Edit, stringResource(R.string.files_edit)) { session.edit() }
    var menu by remember { mutableStateOf(false) }
    Box {
        IconAction(Icons.Rounded.MoreVert, stringResource(R.string.files_more)) { menu = true }
        DropdownMenu(menu, { menu = false }, containerColor = MaterialTheme.colorScheme.surfaceContainerLowest) {
            DropdownMenuItem({ Text(stringResource(R.string.files_copy_path)) }, { menu = false; copy(path) },
                leadingIcon = { Icon(Icons.Rounded.Link, null) })
            DropdownMenuItem({ Text(stringResource(R.string.files_reload)) }, { menu = false; session.open(path) },
                leadingIcon = { Icon(Icons.Rounded.Refresh, null) })
        }
    }
}

@Composable internal fun ColumnScope.FileViewer(session: FileSession) {
    val content = session.content
    val error = session.error
    val path = session.path.orEmpty()
    session.saveError?.let { Banner(stringResource(R.string.files_save_failed, it.text()), Tone.Danger, Modifier.padding(horizontal = Space.l, vertical = Space.s)) }
    Box(Modifier.weight(1f).fillMaxWidth()) {
        when {
            error != null -> EmptyState(Icons.Rounded.CloudOff, stringResource(R.string.ui_could_not_load), error.text(),
                action = stringResource(R.string.ui_retry)) { session.open(path) }
            content == null -> CodeSkeleton()
            session.editing -> Editor(session)
            content.isBinary || content.isBase64 -> Binary(content, path)
            content.content.isEmpty() -> EmptyState(Icons.Outlined.Description, stringResource(R.string.files_blank))
            else -> Column(Modifier.fillMaxSize()) {
                if (!content.editable) Banner(stringResource(R.string.files_read_only), Tone.Neutral,
                    Modifier.padding(horizontal = Space.l, vertical = Space.s), Icons.Outlined.Lock)
                Code(content.content, path)
            }
        }
    }
}

@Composable private fun CodeSkeleton() {
    Column(Modifier.fillMaxWidth().padding(Space.l), verticalArrangement = Arrangement.spacedBy(Space.m)) {
        listOf(0.55f, 0.8f, 0.4f, 0.7f, 0.9f, 0.3f, 0.65f).forEach { Skeleton(Modifier.fillMaxWidth(it).height(12.dp)) }
    }
}

private val codeStyle = TextStyle(fontFamily = FontFamily.Monospace, fontSize = 12.5.sp, lineHeight = 19.sp,
    lineHeightStyle = LineHeightStyle(LineHeightStyle.Alignment.Center, LineHeightStyle.Trim.None))

@Composable private fun inkStyles(): Map<CodeInk, SpanStyle> {
    val dark = LocalDark.current
    val c = MaterialTheme.colorScheme
    return remember(dark, c) {
        mapOf(
            CodeInk.Keyword to SpanStyle(color = if (dark) Color(0xFFFF8AB4) else Color(0xFFAD1F6E)),
            CodeInk.Text to SpanStyle(color = if (dark) Color(0xFF8FD89B) else Color(0xFF1A6E34)),
            CodeInk.Comment to SpanStyle(color = c.outline),
            CodeInk.Number to SpanStyle(color = if (dark) Color(0xFFFFC46B) else Color(0xFF8A5200)),
            CodeInk.Name to SpanStyle(color = if (dark) Color(0xFF8DBBFF) else Color(0xFF0A4DB5)),
        )
    }
}

/** Numbered lines that wrap, laid out lazily so long files stay cheap. */
@Composable private fun Code(source: String, path: String) {
    val name = path.substringAfterLast('/')
    val language = name.substringAfterLast('.', name)
    // Small files are coloured at once; large ones off the main thread.
    var lines by remember(source, path) { mutableStateOf(if (source.length < 50_000) Syntax.lines(source, language) else null) }
    LaunchedEffect(source, path) { if (lines == null) lines = withContext(Dispatchers.Default) { Syntax.lines(source, language) } }
    val rows = lines ?: return CodeSkeleton()
    val inks = inkStyles()
    val c = MaterialTheme.colorScheme
    val measurer = rememberTextMeasurer()
    val density = LocalDensity.current
    val digits = maxOf(2, (rows.lastOrNull { it.number > 0 }?.number ?: 1).toString().length)
    val gutter = remember(digits, density) { with(density) { measurer.measure("0".repeat(digits), codeStyle).size.width.toDp() + 1.dp } }
    LeftToRight { SelectionContainer(Modifier.fillMaxSize().background(c.surfaceContainerLowest)) {
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(start = Space.m, end = Space.m, top = Space.s, bottom = Space.xxl)) {
            items(rows) { line ->
                Row {
                    DisableSelection {
                        Text(if (line.number > 0) line.number.toString() else "", Modifier.width(gutter), style = codeStyle, color = c.outline,
                            textAlign = TextAlign.End, maxLines = 1)
                    }
                    Text(remember(line, inks) {
                        AnnotatedString(line.text, line.spans.map { AnnotatedString.Range(inks.getValue(it.ink), it.start, it.end) })
                    }, Modifier.weight(1f).padding(start = Space.m), style = codeStyle, color = c.onSurface)
                }
            }
        }
    } }
}

@Composable private fun Editor(session: FileSession) {
    val c = MaterialTheme.colorScheme
    val label = stringResource(R.string.files_editor)
    BasicTextField(session.draft, { session.draft = it },
        Modifier.fillMaxSize().background(c.surfaceContainerLowest).padding(horizontal = Space.m, vertical = Space.s).semantics { contentDescription = label },
        enabled = !session.saving, textStyle = codeStyle.copy(color = c.onSurface), cursorBrush = SolidColor(c.primary),
        keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false))
}

/** Decodes an image that came inline, scaled down so a huge one cannot exhaust memory. */
internal fun decodeImage(base64: String): android.graphics.Bitmap? = runCatching {
    val bytes = Base64.decode(base64, Base64.DEFAULT)
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
    var sample = 1
    while (maxOf(bounds.outWidth, bounds.outHeight) / sample > 2048) sample *= 2
    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })
}.getOrNull()

@Composable private fun Binary(content: FileContent, path: String) {
    val name = path.substringAfterLast('/')
    val image = remember(content) { decodeImage(content.content) }
    if (image == null) {
        EmptyState(Icons.Outlined.InsertDriveFile, stringResource(R.string.files_binary_title), stringResource(R.string.files_binary_message))
        return
    }
    val c = MaterialTheme.colorScheme
    Column(Modifier.fillMaxSize().padding(Space.xl), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
        // Small images are enlarged to be seen, but not beyond four times their size.
        val width = with(LocalDensity.current) { (image.width * 4).toDp() }.coerceAtMost(360.dp)
        Image(image.asImageBitmap(), name, Modifier.weight(1f, fill = false).widthIn(max = width).fillMaxWidth()
            .aspectRatio(image.width.toFloat() / image.height).background(c.surfaceContainer), contentScale = ContentScale.Fit)
        Text(stringResource(R.string.files_image_size, image.width, image.height,
            android.text.format.Formatter.formatShortFileSize(androidx.compose.ui.platform.LocalContext.current, content.size)),
            Modifier.padding(top = Space.m), style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant)
    }
}
