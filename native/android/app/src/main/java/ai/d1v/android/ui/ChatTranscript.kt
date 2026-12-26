package ai.d1v.android.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ai.d1v.android.R
import ai.d1v.android.data.ChatRow

internal data class MessageBlock(val text: String, val code: Boolean, val language: String = "")

/**
 * Recognize line-delimited fenced code without evaluating Markdown/HTML or starting a WebView.
 * A live unfinished fence is still monospaced. Preserve other text literally, including URLs.
 */
internal fun messageBlocks(text: String): List<MessageBlock> {
    if (!text.contains("```")) return listOf(MessageBlock(text,false))
    val blocks = mutableListOf<MessageBlock>()
    var inside = false
    var language = ""
    val current = StringBuilder()
    val fence = Regex("^\\s{0,3}(`{3,})(.*)$")
    var length = 0
    fun flush() {
        if (current.isNotEmpty()) blocks.add(MessageBlock(current.toString().removeSuffix("\n"),inside,language))
        current.clear()
    }
    text.lineSequence().forEach { line ->
        val match = fence.matchEntire(line)
        if (!inside && match != null) {
            flush()
            inside = true
            length = match.groupValues[1].length
            language = match.groupValues[2].trim().take(48)
        } else if (inside && match != null && match.groupValues[1].length >= length && match.groupValues[2].isBlank()) {
            flush()
            inside = false
            language = ""
        } else current.append(line).append('\n')
    }
    flush()
    return blocks.ifEmpty { listOf(MessageBlock(text,false)) }
}

@Composable internal fun TranscriptMessage(row: ChatRow) {
    val mine = row.role == "user"
    val error = row.role == "error"
    val tool = row.role == "tool"
    val role = when (row.role) {
        "user" -> stringResource(R.string.ui_you)
        "assistant" -> stringResource(R.string.ui_agent)
        else -> row.role
    }
    Column(Modifier.fillMaxWidth(),horizontalAlignment=if(mine) Alignment.End else Alignment.Start,
        verticalArrangement=Arrangement.spacedBy(Space.xs)) {
        Text(role, style=MaterialTheme.typography.labelMedium,color=MaterialTheme.colorScheme.onSurfaceVariant)
        if(mine || error || tool) {
            Surface(shape=MaterialTheme.shapes.medium,
                color=when { error -> MaterialTheme.colorScheme.errorContainer
                    tool -> MaterialTheme.colorScheme.surfaceContainer
                    else -> MaterialTheme.colorScheme.primaryContainer },
                contentColor=when { error -> MaterialTheme.colorScheme.onErrorContainer
                    tool -> MaterialTheme.colorScheme.onSurface
                    else -> MaterialTheme.colorScheme.onPrimaryContainer },
                modifier=if(mine) Modifier.widthIn(max=560.dp) else Modifier.fillMaxWidth()) {
                SelectionContainer {
                    Text(row.text,Modifier.padding(Space.m),style=MaterialTheme.typography.bodyLarge,
                        fontFamily=if(tool) FontFamily.Monospace else FontFamily.Default)
                }
            }
        } else {
            val blocks=remember(row.text){messageBlocks(row.text)}
            Column(Modifier.fillMaxWidth(),verticalArrangement=Arrangement.spacedBy(Space.m)) {
                SelectionContainer {
                    Column(verticalArrangement=Arrangement.spacedBy(Space.m)) {
                        blocks.forEach { block ->
                            if(block.code) CodeBlock(block)
                            else Text(block.text,style=MaterialTheme.typography.bodyLarge)
                        }
                    }
                }
            }
        }
    }
}

@Composable private fun CodeBlock(block: MessageBlock) {
    Surface(Modifier.fillMaxWidth(),shape=MaterialTheme.shapes.small,color=MaterialTheme.colorScheme.surfaceContainer,
        border=BorderStroke(1.dp,MaterialTheme.colorScheme.outlineVariant)) {
        Column(Modifier.fillMaxWidth()) {
            Text(block.language.ifBlank { stringResource(R.string.ui_code_block) },
                Modifier.fillMaxWidth().padding(horizontal=Space.m,vertical=Space.s),
                style=MaterialTheme.typography.labelMedium,color=MaterialTheme.colorScheme.onSurfaceVariant)
            HorizontalDivider()
            Text(block.text,Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(Space.m),
                fontFamily=FontFamily.Monospace,fontSize=13.sp,lineHeight=20.sp,softWrap=false)
        }
    }
}
