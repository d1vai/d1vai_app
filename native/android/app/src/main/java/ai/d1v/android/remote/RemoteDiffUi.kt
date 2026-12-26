package ai.d1v.android.remote

import ai.d1v.android.ui.LeftToRight
import ai.d1v.android.R
import ai.d1v.android.ui.*
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/** A file and its unified diff. */
internal data class FileDiff(val path: String, val diff: String)

/** "+48 −12". */
@Composable internal fun LineCounts(diff: String) {
    val (added, removed) = remember(diff) { lineChanges(diff) }
    val spoken = stringResource(R.string.remote_lines_changed, added, removed)
    Row(Modifier.clearAndSetSemantics { contentDescription = spoken }, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        if (added > 0) Text("+$added", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.tertiary)
        if (removed > 0) Text("−$removed", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.error)
    }
}

@Composable internal fun DiffSheet(file: FileDiff, close: () -> Unit) {
    val lines = remember(file) { file.diff.trimEnd('\n').lines().dropWhile { it.startsWith("---") || it.startsWith("+++") } }
    val colors = MaterialTheme.colorScheme
    Sheet(file.path.substringAfterLast('/'), close) {
        Row(Modifier.fillMaxWidth().padding(horizontal = Space.xl).padding(bottom = Space.m), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(Space.m)) {
            Text(file.path, Modifier.weight(1f), style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
            LineCounts(file.diff)
        }
        Box(Modifier.weight(1f, fill = false)) { LeftToRight { SelectionContainer {
            LazyColumn(Modifier.fillMaxWidth().fillMaxHeight().background(colors.surfaceContainerLowest), contentPadding = PaddingValues(vertical = Space.s)) {
                items(lines) { line ->
                    val fill = when {
                        line.startsWith("+") -> Tone.Success.colors().container
                        line.startsWith("-") -> Tone.Danger.colors().container
                        else -> Color.Transparent
                    }
                    Text(line.ifEmpty { " " }, Modifier.fillMaxWidth().background(fill).padding(horizontal = Space.m, vertical = 1.dp),
                        style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace, fontSize = 12.sp, lineHeight = 18.sp),
                        color = if (line.startsWith("@@")) colors.onSurfaceVariant else colors.onSurface)
                }
            }
        } } }
    }
}
