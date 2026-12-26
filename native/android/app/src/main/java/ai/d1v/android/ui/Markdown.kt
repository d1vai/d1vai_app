package ai.d1v.android.ui

import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CheckBox
import androidx.compose.material.icons.rounded.CheckBoxOutlineBlank
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.*
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ai.d1v.android.R
import coil.compose.AsyncImage
import kotlinx.coroutines.delay
import org.commonmark.ext.gfm.strikethrough.Strikethrough
import org.commonmark.ext.gfm.strikethrough.StrikethroughExtension
import org.commonmark.ext.gfm.tables.*
import org.commonmark.node.*
import org.commonmark.node.Paragraph
import org.commonmark.parser.Parser

private val parser: Parser = Parser.builder().extensions(listOf(TablesExtension.create(), StrikethroughExtension.create())).build()
private val Mono = FontFamily.Monospace

private fun Node.children() = generateSequence(firstChild) { it.next }

/**
 * An answer, a post or a README. HTML in it is shown as text and never run; images load over https
 * only. An unfinished code fence renders as code, so it can be used on text that is still arriving.
 */
@Composable internal fun MarkdownText(text: String, modifier: Modifier = Modifier, style: TextStyle = MaterialTheme.typography.bodyLarge,
    images: Boolean = true) {
    val root = remember(text) { parser.parse(text) }
    // The text is laid out in the direction it is written in, whatever the language of the app.
    CompositionLocalProvider(LocalLayoutDirection provides directionOf(text, LocalLayoutDirection.current)) {
        SelectionContainer(modifier) {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) { root.children().forEach { MdBlock(it, style, images) } }
        }
    }
}

/** The direction of the first letter that has one; text without letters keeps the app's. */
internal fun directionOf(text: String, fallback: LayoutDirection): LayoutDirection {
    var i = 0
    while (i < text.length) {
        val c = text.codePointAt(i)
        when (Character.getDirectionality(c)) {
            Character.DIRECTIONALITY_LEFT_TO_RIGHT -> return LayoutDirection.Ltr
            Character.DIRECTIONALITY_RIGHT_TO_LEFT, Character.DIRECTIONALITY_RIGHT_TO_LEFT_ARABIC -> return LayoutDirection.Rtl
        }
        i += Character.charCount(c)
    }
    return fallback
}

@Composable private fun MdBlock(node: Node, style: TextStyle, images: Boolean) {
    val c = MaterialTheme.colorScheme
    when (node) {
        is Heading -> Inline(node, when (node.level) {
            1 -> MaterialTheme.typography.headlineSmall; 2 -> MaterialTheme.typography.titleLarge
            else -> MaterialTheme.typography.titleMedium }, Modifier.padding(top = if (node.previous == null) 0.dp else 6.dp))
        is Paragraph -> {
            val image = (node.firstChild as? Image)?.takeIf { it.next == null }
            if (image != null) Picture(image, images) else Inline(node, style)
        }
        is BulletList, is OrderedList -> Items(node, style, images)
        is BlockQuote -> Column(Modifier.drawBehind {
            drawRoundRect(c.outlineVariant, Offset.Zero, Size(3.dp.toPx(), size.height), androidx.compose.ui.geometry.CornerRadius(2.dp.toPx()))
        }.padding(start = 14.dp), verticalArrangement = Arrangement.spacedBy(Space.s)) {
            CompositionLocalProvider(LocalContentColor provides c.onSurfaceVariant) { node.children().forEach { MdBlock(it, style, images) } }
        }
        is FencedCodeBlock -> CodeCard(node.literal.trimEnd('\n'), node.info?.substringBefore(' ').orEmpty())
        is IndentedCodeBlock -> CodeCard(node.literal.trimEnd('\n'))
        is ThematicBreak -> HorizontalDivider(Modifier.padding(vertical = Space.xs), color = c.outlineVariant)
        is TableBlock -> Table(node, style)
        is HtmlBlock -> Text(node.literal, style = style)
        else -> node.children().forEach { MdBlock(it, style, images) }
    }
}

@Composable private fun Items(list: Node, style: TextStyle, images: Boolean) {
    val start = (list as? OrderedList)?.markerStartNumber ?: 1
    Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
        list.children().forEachIndexed { index, item ->
            // GitHub task items: "[ ] " and "[x] " at the start of the first line.
            val lead = (item.firstChild?.firstChild as? org.commonmark.node.Text)
            val literal = lead?.literal.orEmpty()
            val task = when { literal.startsWith("[ ] ") -> false; literal.startsWith("[x] ", true) -> true; else -> null }
            Row(horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                if (task != null) Icon(if (task) Icons.Rounded.CheckBox else Icons.Rounded.CheckBoxOutlineBlank, null, Modifier.padding(top = 3.dp).size(18.dp),
                    tint = if (task) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outline)
                else Text(if (list is OrderedList) "${start + index}." else "•", Modifier.widthIn(min = 16.dp), style = style, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                    item.children().forEachIndexed { i, child -> if (i == 0 && task != null) Inline(child, style, drop = 4) else MdBlock(child, style, images) }
                }
            }
        }
    }
}

@Composable private fun Picture(image: Image, load: Boolean) {
    val alt = (image.firstChild as? org.commonmark.node.Text)?.literal
    if (load && image.destination.startsWith("https://")) AsyncImage(image.destination, alt,
        Modifier.fillMaxWidth().heightIn(max = 420.dp).clip(MaterialTheme.shapes.small), contentScale = ContentScale.Fit, alignment = Alignment.CenterStart)
    else Text(alt ?: image.destination, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable private fun Inline(node: Node, style: TextStyle, modifier: Modifier = Modifier, drop: Int = 0) {
    val c = MaterialTheme.colorScheme
    val open by rememberUpdatedState(rememberLinkOpener())
    val value = remember(node, c, drop) {
        buildAnnotatedString {
            fun walk(n: Node) {
                when (n) {
                    is org.commonmark.node.Text -> append(n.literal)
                    is SoftLineBreak, is HardLineBreak -> append('\n')
                    is Code -> withStyle(SpanStyle(fontFamily = Mono, fontSize = 0.9.em(), background = c.surfaceContainerHigh)) { append("\u2009" + n.literal + "\u2009") }
                    is StrongEmphasis -> withStyle(SpanStyle(fontWeight = FontWeight.SemiBold)) { n.children().forEach(::walk) }
                    is Emphasis -> withStyle(SpanStyle(fontStyle = FontStyle.Italic)) { n.children().forEach(::walk) }
                    is Strikethrough -> withStyle(SpanStyle(textDecoration = TextDecoration.LineThrough)) { n.children().forEach(::walk) }
                    is Link -> withLink(LinkAnnotation.Clickable(n.destination, TextLinkStyles(SpanStyle(color = c.primary))) { open(n.destination) }) { n.children().forEach(::walk) }
                    is HtmlInline -> append(n.literal)
                    else -> n.children().forEach(::walk)
                }
            }
            node.children().forEach(::walk)
        }.let { if (drop > 0) it.subSequence(drop.coerceAtMost(it.length), it.length) else it }
    }
    Text(value, modifier, style = style)
}
private fun Double.em() = androidx.compose.ui.unit.TextUnit(toFloat(), androidx.compose.ui.unit.TextUnitType.Em)

@Composable private fun Table(table: TableBlock, style: TextStyle) {
    val c = MaterialTheme.colorScheme
    val rows = remember(table) { table.children().flatMap { it.children() }.map { row -> row to row.children().toList() }.toList() }
    val columns = rows.maxOfOrNull { it.second.size } ?: return
    val shape = RoundedCornerShape(10.dp)
    Row(Modifier.horizontalScroll(rememberScrollState())) {
        // Columns size to their own content; rows line up because every cell of a row has one height.
        androidx.compose.ui.layout.Layout(content = {
            rows.forEach { (row, cells) -> repeat(columns) { i ->
                Box(Modifier.background(if (row.parent is TableHead) c.surfaceContainer else c.surfaceContainerLowest).border(0.5.dp, c.outlineVariant).padding(horizontal = 10.dp, vertical = 7.dp)) {
                    cells.getOrNull(i)?.let { Inline(it, MaterialTheme.typography.bodyMedium.let { s -> if (row.parent is TableHead) s.copy(fontWeight = FontWeight.SemiBold) else s }) }
                }
            } }
        }, modifier = Modifier.clip(shape).border(1.dp, c.outlineVariant, shape)) { measurables, _ ->
            val limit = 240.dp.roundToPx()
            val widths = IntArray(columns) { col -> (rows.indices).maxOf { r -> measurables[r * columns + col].maxIntrinsicWidth(10_000) }.coerceAtMost(limit) }
            val heights = IntArray(rows.size) { r -> (0 until columns).maxOf { col -> measurables[r * columns + col].minIntrinsicHeight(widths[col]) } }
            val placed = measurables.mapIndexed { i, m -> m.measure(androidx.compose.ui.unit.Constraints.fixed(widths[i % columns], heights[i / columns])) }
            layout(widths.sum(), heights.sum()) {
                var y = 0
                rows.indices.forEach { r -> var x = 0; repeat(columns) { col -> placed[r * columns + col].place(x, y); x += widths[col] }; y += heights[r] }
            }
        }
    }
}

/** Code with its language and a copy button. Long lines scroll sideways, they never wrap. */
@Composable internal fun CodeCard(code: String, language: String = "", modifier: Modifier = Modifier) {
    val c = MaterialTheme.colorScheme
    val clipboard = LocalClipboardManager.current
    var copied by remember { mutableStateOf(false) }
    LaunchedEffect(copied) { if (copied) { delay(1600); copied = false } }
    Column(modifier.fillMaxWidth().clip(MaterialTheme.shapes.small).background(c.surfaceContainer)) {
        Row(Modifier.fillMaxWidth().padding(start = 14.dp), verticalAlignment = Alignment.CenterVertically) {
            DisableSelectionText(language.ifBlank { stringResource(R.string.ui_code_block) }, Modifier.weight(1f))
            IconButton({ clipboard.setText(AnnotatedString(code)); copied = true }, Modifier.size(40.dp)) {
                Icon(if (copied) Icons.Rounded.Check else Icons.Rounded.ContentCopy, stringResource(if (copied) R.string.ui_copied else R.string.ui_copy), Modifier.size(16.dp),
                    tint = if (copied) c.tertiary else c.onSurfaceVariant)
            }
        }
        LeftToRight {
            Text(code, Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(start = 14.dp, end = 14.dp, bottom = 14.dp),
                style = MaterialTheme.typography.bodySmall.copy(fontFamily = Mono, fontSize = 13.sp, lineHeight = 19.sp), softWrap = false)
        }
    }
}
@Composable private fun DisableSelectionText(text: String, modifier: Modifier) = androidx.compose.foundation.text.selection.DisableSelection {
    Text(text, modifier, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
}
