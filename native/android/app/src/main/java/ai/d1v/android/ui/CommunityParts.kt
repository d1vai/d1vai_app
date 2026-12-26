package ai.d1v.android.ui

import android.content.Context
import android.content.Intent
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ai.d1v.android.R
import ai.d1v.android.data.*
import coil.compose.AsyncImage
import java.text.NumberFormat

/** The server's own words when it sent some, as on the iPhone; otherwise what kind of failure it was. */
internal fun communityError(context: Context, e: Exception): String {
    val said = (e as? ApiFailure)?.takeIf { it.status != 401 }?.message
    return said?.takeUnless { it.isBlank() || it.startsWith("Request failed") } ?: context.getString(failure(e))
}

internal fun communityShare(context: Context, url: String, title: String) {
    val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, url).putExtra(Intent.EXTRA_SUBJECT, title)
    runCatching { context.startActivity(Intent.createChooser(send, null)) }
}

/** `social-proof` -> `Social Proof`. */
internal fun communityLabel(raw: String): String =
    raw.split('-', '_', ' ').filter(String::isNotEmpty).joinToString(" ") { it.replaceFirstChar(Char::uppercase) }

/** The picture, or a tinted tile derived from the name while it loads or when there is none. */
@Composable internal fun CommunityCover(url: String?, seed: String, modifier: Modifier = Modifier,
    icon: ImageVector = Icons.Rounded.AutoAwesomeMotion, ratio: Float = 16f / 9f, bitmap: ImageBitmap? = null) {
    val hue = (seed.fold(5381) { h, ch -> (h * 33 + ch.code) % 100_003 } % 360).toFloat()
    Box(modifier.fillMaxWidth().aspectRatio(ratio).background(
        Brush.linearGradient(listOf(Color.hsv(hue, 0.42f, 0.84f), Color.hsv((hue + 32f) % 360f, 0.56f, 0.62f)))), contentAlignment = Alignment.Center) {
        Icon(icon, null, Modifier.size(36.dp), tint = Color.White.copy(alpha = 0.85f))
        if (bitmap != null) Image(bitmap, null, Modifier.matchParentSize(), contentScale = ContentScale.Crop)
        else CommunityLinks.secure(url)?.let { AsyncImage(it, null, Modifier.matchParentSize(), contentScale = ContentScale.Crop) }
    }
}

@Composable internal fun CommunityAvatar(url: String?, name: String, size: Dp = 24.dp) {
    val c = MaterialTheme.colorScheme
    Box(Modifier.size(size).clip(CircleShape).background(c.primaryContainer).clearAndSetSemantics {}, contentAlignment = Alignment.Center) {
        Text(name.take(1).uppercase(), fontSize = (size.value * 0.42f).sp, lineHeight = (size.value * 0.5f).sp, fontWeight = FontWeight.SemiBold, color = c.onPrimaryContainer)
        CommunityLinks.secure(url)?.let { AsyncImage(it, null, Modifier.matchParentSize(), contentScale = ContentScale.Crop) }
    }
}

/** A heart with its count; a touch target of its own, so liking does not open the card. */
@Composable internal fun CommunityLikeButton(likes: Int, liked: Boolean, modifier: Modifier = Modifier, filled: Boolean = false, onClick: () -> Unit) {
    val c = MaterialTheme.colorScheme
    val count = pluralStringResource(R.plurals.community_likes, likes, likes)
    val action = stringResource(if (liked) R.string.community_unlike else R.string.community_like)
    Row(modifier.clip(CircleShape).background(if (filled) c.surfaceContainer else Color.Transparent)
        .clickable(onClickLabel = action, role = Role.Button, onClick = onClick)
        .heightIn(min = 48.dp).widthIn(min = 56.dp).padding(horizontal = if (filled) Space.l else Space.s)
        .semantics(mergeDescendants = true) { contentDescription = count; selected = liked },
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally)) {
        Icon(if (liked) Icons.Rounded.Favorite else Icons.Rounded.FavoriteBorder, null, Modifier.size(20.dp), tint = if (liked) c.error else c.onSurfaceVariant)
        Text(NumberFormat.getIntegerInstance().format(likes), Modifier.clearAndSetSemantics {}, style = MaterialTheme.typography.labelLarge, color = c.onSurface)
    }
}

@Composable internal fun CommunityPostCard(post: CommunityPost, like: () -> Unit, modifier: Modifier = Modifier,
    cover: ImageBitmap? = null, open: (() -> Unit)? = null) {
    Card(modifier, open) {
        CommunityCover(post.coverUrl, post.slug, bitmap = cover)
        Column(Modifier.padding(start = Space.l, end = Space.s, top = Space.m, bottom = Space.xs)) {
            Row(Modifier.padding(end = Space.s), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                Text(post.title, Modifier.weight(1f, fill = false), style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (post.status.isNotEmpty() && !post.published) StatusPill(stringResource(R.string.community_draft), icon = Icons.Rounded.Edit)
            }
            Text(post.summary, Modifier.padding(top = Space.xs, end = Space.s), style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant, minLines = 2, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                CommunityAvatar(post.authorPicture, post.authorName, 24.dp)
                Text(post.authorName, Modifier.weight(1f), style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                CommunityLikeButton(post.likes, post.liked, onClick = like)
            }
        }
    }
}

@Composable internal fun CommunityComponentCard(component: CommunityComponent, like: () -> Unit, open: () -> Unit) {
    Card(onClick = open) {
        CommunityCover(component.previewImage, component.slug, icon = Icons.Rounded.Widgets, ratio = 16f / 10f)
        Column(Modifier.padding(start = Space.l, end = Space.s, top = Space.m, bottom = Space.xs)) {
            Text(component.title, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(component.summary, Modifier.padding(top = Space.xs, end = Space.s), style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant, minLines = 2, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.weight(1f)) { if (component.category.isNotBlank()) StatusPill(communityLabel(component.category)) }
                CommunityLikeButton(component.likes, component.liked, onClick = like)
            }
        }
    }
}

/** What a skill can do once installed, as the security scan reports it. */
@Composable internal fun CommunityRisk(level: String) {
    when (level.lowercase()) {
        "" -> {}
        "content_only", "safe" -> StatusPill(stringResource(R.string.community_risk_instructions), Tone.Success, Icons.Rounded.VerifiedUser)
        "scripts" -> StatusPill(stringResource(R.string.community_risk_scripts), Tone.Warning, Icons.Rounded.GppMaybe)
        "executes_code", "advanced" -> StatusPill(stringResource(R.string.community_risk_code), Tone.Danger, Icons.Rounded.GppMaybe)
        else -> StatusPill(communityLabel(level))
    }
}

@Composable internal fun CommunitySkillCard(skill: CommunitySkill, open: () -> Unit) {
    Card(onClick = open) {
        Column(Modifier.padding(Space.l), verticalArrangement = Arrangement.spacedBy(Space.s)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.m)) {
                EmojiAvatar(null, 40.dp, Icons.Rounded.AutoFixHigh)
                Column(Modifier.weight(1f)) {
                    Text(skill.name, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (skill.publisher.isNotBlank()) Text(skill.publisher, style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
            Text(skill.summary, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                minLines = 3, maxLines = 3, overflow = TextOverflow.Ellipsis)
            Row(horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                if (skill.category.isNotBlank()) StatusPill(communityLabel(skill.category))
                CommunityRisk(skill.risk)
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable internal fun CommunityTags(tags: List<String>, modifier: Modifier = Modifier) {
    FlowRow(modifier, horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        tags.forEach {
            Text("#$it", Modifier.background(MaterialTheme.colorScheme.surfaceContainer, CircleShape).padding(horizontal = 10.dp, vertical = 4.dp),
                style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

/** One column per week, darker for busier days. The cells shrink so that six months fit a phone. */
@Composable internal fun CommunityHeatmap(activity: CommunityActivity, description: String) {
    val weeks = activity.weeks()
    if (weeks.isEmpty()) return
    val peak = activity.days.maxOf { it.second }.coerceAtLeast(1)
    val accent = MaterialTheme.colorScheme.primary
    val quiet = MaterialTheme.colorScheme.surfaceContainerHigh
    fun shade(level: Float) = if (level <= 0f) quiet else accent.copy(alpha = 0.25f + 0.75f * level)
    Column(Modifier.clearAndSetSemantics { contentDescription = description }, verticalArrangement = Arrangement.spacedBy(Space.s)) {
        BoxWithConstraints(Modifier.fillMaxWidth()) {
            val gap = 2.5.dp
            val cell = minOf((maxWidth - gap * (weeks.size - 1)) / weeks.size, 14.dp)
            Canvas(Modifier.width(cell * weeks.size + gap * (weeks.size - 1)).height(cell * 7 + gap * 6)) {
                val side = cell.toPx()
                val step = side + gap.toPx()
                weeks.forEachIndexed { x, week ->
                    week.forEachIndexed { y, count ->
                        if (count != null) drawRoundRect(shade(if (count == 0) 0f else kotlin.math.sqrt(count.toFloat() / peak)),
                            Offset(x * step, y * step), Size(side, side), CornerRadius(side * 0.22f))
                    }
                }
            }
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.xs)) {
            val small = MaterialTheme.typography.labelSmall
            val grey = MaterialTheme.colorScheme.onSurfaceVariant
            Text(stringResource(R.string.community_less), style = small, color = grey)
            listOf(0f, 0.25f, 0.5f, 0.75f, 1f).forEach { Box(Modifier.size(10.dp).background(shade(it), RoundedCornerShape(2.dp))) }
            Text(stringResource(R.string.community_more_activity), style = small, color = grey)
        }
    }
}
