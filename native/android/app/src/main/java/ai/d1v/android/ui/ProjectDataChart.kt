package ai.d1v.android.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import ai.d1v.android.R

/** One bar. `line` is a second figure drawn as a line over the bars; `detail` is read out on a tap. */
internal data class ChartPoint(val label: String, val value: Double, val line: Double? = null, val detail: String)

/**
 * Bars on a light baseline in the accent colour, with the maximum at the top, the first and last
 * label below, and the figures of a bar when it is tapped.
 */
@Composable internal fun BarChart(points: List<ChartPoint>, maximum: String, description: String, modifier: Modifier = Modifier) {
    if (points.isEmpty()) return
    val c = MaterialTheme.colorScheme
    var selected by remember(points) { mutableStateOf<Int?>(null) }
    val top = points.maxOf { maxOf(it.value, it.line ?: 0.0) }.takeIf { it > 0 } ?: 1.0
    val bar = c.primary.copy(alpha = if (points.any { it.line != null }) 0.32f else 0.7f)
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        val pick = selected?.let(points::getOrNull)
        Text(pick?.let { stringResource(R.string.data_chart_point, it.label, it.detail) } ?: maximum,
            style = MaterialTheme.typography.labelMedium, color = if (pick != null) c.onSurface else c.onSurfaceVariant)
        Canvas(Modifier.fillMaxWidth().height(148.dp).semantics { contentDescription = description }.pointerInput(points) {
            detectTapGestures { at ->
                val index = (at.x / size.width * points.size).toInt().coerceIn(0, points.lastIndex)
                selected = if (selected == index) null else index
            }
        }) {
            val slot = size.width / points.size
            val width = (slot * 0.68f).coerceAtMost(28.dp.toPx())
            val base = size.height - 1.dp.toPx()
            fun y(value: Double) = base - (value / top).toFloat() * (base - 2.dp.toPx())
            drawLine(c.outlineVariant, Offset(0f, y(top)), Offset(size.width, y(top)), 1.dp.toPx())
            points.forEachIndexed { i, p ->
                if (p.value <= 0) return@forEachIndexed
                val height = (base - y(p.value)).coerceAtLeast(2.dp.toPx())
                val radius = CornerRadius(minOf(3.dp.toPx(), width / 2, height / 2))
                drawRoundRect(if (selected == i) c.primary else bar, Offset(i * slot + (slot - width) / 2, base - height), Size(width, height), radius)
            }
            if (points.any { it.line != null }) {
                val path = Path()
                points.forEachIndexed { i, p ->
                    val x = i * slot + slot / 2
                    if (i == 0) path.moveTo(x, y(p.line ?: 0.0)) else path.lineTo(x, y(p.line ?: 0.0))
                }
                drawPath(path, c.primary, style = Stroke(2.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round))
                selected?.let { i -> drawCircle(c.primary, 4.dp.toPx(), Offset(i * slot + slot / 2, y(points[i].line ?: 0.0))) }
            }
            drawLine(c.outline.copy(alpha = 0.5f), Offset(0f, base), Offset(size.width, base), 1.dp.toPx())
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            Text(points.first().label, style = MaterialTheme.typography.labelSmall, color = c.onSurfaceVariant)
            if (points.size > 1) Text(points.last().label, style = MaterialTheme.typography.labelSmall, color = c.onSurfaceVariant)
        }
    }
}

@Composable internal fun ChartLegend(bars: String, line: String) {
    val c = MaterialTheme.colorScheme
    Row(horizontalArrangement = Arrangement.spacedBy(Space.l), verticalAlignment = Alignment.CenterVertically) {
        listOf(bars to false, line to true).forEach { (label, isLine) ->
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Canvas(Modifier.size(12.dp, if (isLine) 2.dp else 12.dp)) {
                    drawRoundRect(if (isLine) c.primary else c.primary.copy(alpha = 0.32f), cornerRadius = CornerRadius(3.dp.toPx()))
                }
                Text(label, style = MaterialTheme.typography.labelMedium, color = c.onSurfaceVariant)
            }
        }
    }
}
