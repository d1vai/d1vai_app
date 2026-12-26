package ai.d1v.android.ui

import ai.d1v.android.R
import ai.d1v.android.data.ProjectsCatalog
import ai.d1v.android.data.Template
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AutoAwesome
import androidx.compose.material.icons.outlined.Dashboard
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp

@Suppress("UNCHECKED_CAST")
@Composable internal fun TemplatesScreen() {
    val shell = LocalShell.current
    val catalog = remember(shell.api) { ProjectsCatalog(shell.api) }
    val data = rememberLoadable { catalog.templates() }
    val selected = LocalEntry.current?.route?.arg(0).orEmpty()
    fun pick(repo: String) {
        val below = shell.nav.stack.getOrNull(shell.nav.stack.size - 2)
        val target = below?.kept?.get(PickedTemplate) as? MutableState<String?>
        if (target != null) {
            target.value = repo
            shell.nav.pop()
        } else shell.nav.replace(Route("projects/new", repo))
    }
    Page(stringResource(R.string.projects_templates), { shell.nav.pop() }) {
        Refreshable(data) { templates -> TemplateGrid(templates, selected, ::pick) }
    }
}

@Composable private fun TemplateGrid(templates: List<Template>, selected: String, pick: (String) -> Unit) {
    val c = MaterialTheme.colorScheme
    Readable(Modifier.fillMaxSize()) {
        LazyVerticalGrid(GridCells.Adaptive(156.dp), Modifier.fillMaxSize(),
            contentPadding = PaddingValues(Space.l, Space.s, Space.l, Space.xxl),
            horizontalArrangement = Arrangement.spacedBy(Space.m), verticalArrangement = Arrangement.spacedBy(Space.m)) {
            item(span = { GridItemSpan(maxLineSpan) }) {
                Card(Modifier.semantics { this.selected = selected.isEmpty() }) {
                    ListRow(stringResource(R.string.projects_automatic), subtitle = stringResource(R.string.projects_template_hint),
                        icon = Icons.Outlined.AutoAwesome, subtitleLines = 3,
                        trailing = { if (selected.isEmpty()) Icon(Icons.Rounded.Check, null, tint = c.primary) }) { pick("") }
                }
            }
            if (templates.isEmpty()) item(span = { GridItemSpan(maxLineSpan) }) {
                EmptyState(Icons.Outlined.Dashboard, stringResource(R.string.projects_templates_empty))
            }
            items(templates, key = { it.repo }) { template ->
                TemplateCard(template, template.repo == selected) { pick(template.repo) }
            }
        }
    }
}

@Composable private fun TemplateCard(template: Template, on: Boolean, pick: () -> Unit) {
    val c = MaterialTheme.colorScheme
    Card(Modifier.semantics { selected = on }, onClick = pick) {
        Box(Modifier.padding(Space.s)) {
            TemplatePicture(template.category, Modifier.fillMaxWidth().height(92.dp))
            if (on) Box(Modifier.align(Alignment.TopEnd).padding(6.dp).size(24.dp).background(c.primary, CircleShape), contentAlignment = Alignment.Center) {
                Icon(Icons.Rounded.Check, null, Modifier.size(16.dp), tint = c.onPrimary)
            }
        }
        Column(Modifier.padding(start = Space.m, end = Space.m, bottom = Space.m), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(template.name, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(template.summary, style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant,
                minLines = 3, maxLines = 3, overflow = TextOverflow.Ellipsis)
        }
    }
}

/** A sketch of the kind of page the template starts with; the server has no screenshots. */
@Composable private fun TemplatePicture(category: String, modifier: Modifier) {
    val c = MaterialTheme.colorScheme
    val accent = c.primary
    val soft = c.primary.copy(alpha = 0.28f)
    val line = c.primary.copy(alpha = 0.16f)
    Box(modifier.background(c.primaryContainer.copy(alpha = 0.55f), MaterialTheme.shapes.small)) {
        Canvas(Modifier.fillMaxSize().padding(12.dp)) {
            val w = size.width
            val h = size.height
            fun block(x: Float, y: Float, width: Float, height: Float, color: androidx.compose.ui.graphics.Color) =
                drawRoundRect(color, Offset(x * w, y * h), Size(width * w, height * h), CornerRadius(4.dp.toPx()))
            when (category.lowercase()) {
                "saas", "dashboard" -> {
                    block(0f, 0f, 0.22f, 1f, soft)
                    block(0.28f, 0f, 0.34f, 0.28f, line); block(0.66f, 0f, 0.34f, 0.28f, line)
                    listOf(0.35f, 0.55f, 0.45f, 0.68f, 0.6f).forEachIndexed { i, v ->
                        block(0.28f + i * 0.152f, 1f - v, 0.11f, v, if (i == 3) accent else soft)
                    }
                }
                "commerce", "ecommerce", "shop" -> {
                    block(0f, 0f, 0.3f, 0.12f, soft); block(0.82f, 0f, 0.18f, 0.12f, accent)
                    for (i in 0..2) {
                        block(i * 0.35f, 0.24f, 0.3f, 0.5f, soft)
                        block(i * 0.35f, 0.82f, 0.2f, 0.08f, line)
                    }
                }
                "marketing", "landing" -> {
                    block(0.18f, 0.04f, 0.64f, 0.17f, soft); block(0.28f, 0.3f, 0.44f, 0.1f, line)
                    block(0.37f, 0.5f, 0.26f, 0.18f, accent)
                    for (i in 0..2) block(i * 0.35f, 0.82f, 0.3f, 0.18f, line)
                }
                else -> {
                    block(0f, 0f, 0.4f, 0.16f, soft)
                    block(0f, 0.3f, 1f, 0.1f, line); block(0f, 0.48f, 0.82f, 0.1f, line); block(0f, 0.66f, 0.92f, 0.1f, line)
                    block(0f, 0.84f, 0.3f, 0.16f, accent)
                }
            }
        }
    }
}
