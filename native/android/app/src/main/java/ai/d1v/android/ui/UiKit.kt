package ai.d1v.android.ui

import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.unit.LayoutDirection
import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import androidx.annotation.StringRes
import androidx.compose.animation.core.*
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ai.d1v.android.R
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

// ---- Loading -------------------------------------------------------------------------------

internal sealed interface Resource<out T> {
    data object Loading : Resource<Nothing>
    data class Ready<T>(val value: T) : Resource<T>
    data class Failed(@StringRes val message: Int) : Resource<Nothing>
}

@Composable
internal fun <T> load(vararg keys: Any?, block: suspend () -> T): Resource<T> = key(keys.toList()) {
    val latest by rememberUpdatedState(block)
    val result by produceState<Resource<T>>(Resource.Loading) {
        value = try { Resource.Ready(latest()) } catch (e: CancellationException) { throw e }
        catch (e: Exception) { Resource.Failed(failure(e)) }
    }
    result
}

/**
 * Content that stays on screen while it is read again. The first read shows a skeleton, a failed
 * refresh keeps the old content and says so. `reload` can be called from anywhere on the main thread.
 */
@Stable internal class Loadable<T>(private val scope: CoroutineScope, private val block: suspend () -> T) {
    var value by mutableStateOf<T?>(null)
    var loading by mutableStateOf(true); private set
    @get:StringRes var error by mutableIntStateOf(0); private set
    private var job: Job? = null
    fun reload() {
        job?.cancel()
        loading = true
        job = scope.launch {
            try { value = block(); error = 0; loading = false }
            catch (e: CancellationException) { throw e }
            catch (e: Exception) { error = failure(e); loading = false }
        }
    }
}

/** Kept with the screen's back stack entry, so coming back shows the content at once. */
@Composable internal fun <T> rememberLoadable(vararg keys: Any?, block: suspend () -> T): Loadable<T> {
    val entry = LocalEntry.current
    val here = rememberCoroutineScope()
    val id = listOf(currentCompositeKeyHash, *keys)
    @Suppress("UNCHECKED_CAST")
    val data = remember(entry, id) {
        entry?.kept?.getOrPut(id) { Loadable(entry.scope, block).also { it.reload() } } as Loadable<T>?
            ?: Loadable(here, block).also { it.reload() }
    }
    LaunchedEffect(data) { if (entry?.takeStale(id) == true) data.reload() }
    return data
}

@OptIn(ExperimentalMaterial3Api::class)
/** Pull to refresh around a scrolling screen, with the first-load skeleton and the full-page error. */
@Composable internal fun <T : Any> Refreshable(
    data: Loadable<T>, modifier: Modifier = Modifier,
    skeleton: @Composable () -> Unit = { SkeletonRows() },
    content: @Composable (T) -> Unit,
) {
    val value = data.value
    // The indicator belongs to a pull; the first load has its own placeholder.
    PullToRefreshBox(isRefreshing = data.loading && value != null, onRefresh = data::reload, modifier = modifier.fillMaxSize()) {
        when {
            value != null -> Column(Modifier.fillMaxSize()) {
                if (data.error != 0) Banner(stringResource(data.error), Tone.Danger, Modifier.padding(horizontal = Space.l, vertical = Space.s),
                    action = stringResource(R.string.ui_retry), onAction = data::reload)
                content(value)
            }
            data.loading -> skeleton()
            else -> FailedState(data.error, data::reload)
        }
    }
}

@Composable internal fun <T> Content(r: Resource<T>, retry: () -> Unit, content: @Composable (T) -> Unit) {
    when (r) {
        Resource.Loading -> Progress()
        is Resource.Failed -> ErrorPanel(r.message, retry)
        is Resource.Ready -> content(r.value)
    }
}

@Composable internal fun Progress(@StringRes label: Int = R.string.ui_loading) {
    Row(Modifier.fillMaxWidth().padding(Space.l).semantics { liveRegion = LiveRegionMode.Polite },
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.m, Alignment.CenterHorizontally)) {
        CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
        Text(stringResource(label), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** A grey block where content will be. */
@Composable internal fun Skeleton(modifier: Modifier = Modifier) {
    val alpha by rememberInfiniteTransition(label = "skeleton").animateFloat(0.45f, 1f,
        infiniteRepeatable(tween(850), RepeatMode.Reverse), label = "alpha")
    val color = MaterialTheme.colorScheme.surfaceContainerHigh
    Box(modifier.clip(RoundedCornerShape(8.dp)).drawBehind { drawRect(color, alpha = alpha) })
}

@Composable internal fun SkeletonRows(rows: Int = 5) {
    val label = stringResource(R.string.ui_loading)
    Readable(Modifier.fillMaxSize()) {
        Column(Modifier.padding(Space.l).clearAndSetSemantics { contentDescription = label }, verticalArrangement = Arrangement.spacedBy(Space.m)) {
            repeat(rows) {
                Card(Modifier) {
                    Row(Modifier.padding(Space.l), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.m)) {
                        Skeleton(Modifier.size(42.dp))
                        Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
                            Skeleton(Modifier.fillMaxWidth(0.5f).height(14.dp))
                            Skeleton(Modifier.fillMaxWidth(0.8f).height(11.dp))
                        }
                    }
                }
            }
        }
    }
}

// ---- Page structure ------------------------------------------------------------------------

/** The bar of a pushed screen: an arrow, a one-line title with an optional second line, icon actions. */
@Composable internal fun TopBar(title: String, back: (() -> Unit)?, subtitle: String? = null, modifier: Modifier = Modifier,
    actions: @Composable RowScope.() -> Unit = {}) {
    Row(modifier.fillMaxWidth().heightIn(min = 56.dp).padding(start = if (back == null) Space.l else Space.xs, end = Space.xs),
        verticalAlignment = Alignment.CenterVertically) {
        if (back != null) IconAction(Icons.AutoMirrored.Rounded.ArrowBack, stringResource(R.string.ui_back), onClick = back)
        Column(Modifier.weight(1f).padding(horizontal = Space.xs)) {
            Text(title, Modifier.semantics { heading() }, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (!subtitle.isNullOrBlank()) Text(subtitle, style = MaterialTheme.typography.labelMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        actions()
    }
}

/** The title of a root tab, large, with icon actions on its line. */
@Composable internal fun LargeTitle(title: String, modifier: Modifier = Modifier, actions: @Composable RowScope.() -> Unit = {}) {
    Row(modifier.fillMaxWidth().heightIn(min = 60.dp).padding(start = Space.l, end = Space.xs), verticalAlignment = Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f).semantics { heading() }, style = MaterialTheme.typography.headlineLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
        actions()
    }
}

/** A pushed screen: bar, then content that starts under it. */
@Composable internal fun Page(title: String, back: (() -> Unit)?, subtitle: String? = null,
    actions: @Composable RowScope.() -> Unit = {}, content: @Composable ColumnScope.() -> Unit) {
    Column(Modifier.fillMaxSize()) { TopBar(title, back, subtitle, actions = actions); content() }
}

@Composable internal fun Heading(@StringRes title: Int, caption: String? = null, back: (() -> Unit)? = null) =
    TopBar(stringResource(title), back, caption)

@Composable internal fun IconAction(icon: ImageVector, label: String, modifier: Modifier = Modifier, enabled: Boolean = true,
    tint: Color = MaterialTheme.colorScheme.onSurface, onClick: () -> Unit) {
    IconButton(onClick, modifier.size(48.dp), enabled) {
        Icon(icon, label, Modifier.size(22.dp), tint = if (enabled) tint else tint.copy(alpha = 0.35f))
    }
}

/** The small grey title above a card. */
@Composable internal fun SectionLabel(title: String, modifier: Modifier = Modifier, action: String? = null, onAction: () -> Unit = {}) {
    Row(modifier.fillMaxWidth().padding(horizontal = Space.xs), verticalAlignment = Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f).semantics { heading() }, style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        if (action != null) Text(action, Modifier.clip(CircleShape).clickable(role = Role.Button, onClick = onAction).padding(horizontal = Space.s, vertical = Space.xs),
            style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary)
    }
}
@Composable internal fun SectionLabel(@StringRes title: Int, modifier: Modifier = Modifier) = SectionLabel(stringResource(title), modifier)

/** A plain card. No border and no shadow: it stands out by its colour against the page. */
@Composable internal fun Card(modifier: Modifier = Modifier, onClick: (() -> Unit)? = null, content: @Composable ColumnScope.() -> Unit) {
    val shape = MaterialTheme.shapes.medium
    val color = MaterialTheme.colorScheme.surfaceContainerLowest
    if (onClick == null) Surface(modifier.fillMaxWidth(), shape, color) { Column(content = content) }
    else Surface(onClick, modifier.fillMaxWidth(), shape = shape, color = color) { Column(content = content) }
}
@Composable internal fun GroupSurface(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) = Card(modifier, content = content)

/** Between the rows of a card, inset to the text when the rows have a leading icon. */
@Composable internal fun RowDivider(inset: Dp = Space.l) = HorizontalDivider(Modifier.padding(start = inset), color = MaterialTheme.colorScheme.outlineVariant)
internal val IconRowInset = 52.dp

/** One row of a card. `trailing` replaces the arrow; without `onClick` there is no arrow. */
@Composable internal fun ListRow(
    title: String, modifier: Modifier = Modifier, subtitle: String? = null, icon: ImageVector? = null,
    iconTint: Color = MaterialTheme.colorScheme.primary, value: String? = null, danger: Boolean = false, enabled: Boolean = true,
    leading: (@Composable () -> Unit)? = null, trailing: (@Composable () -> Unit)? = null, subtitleLines: Int = 2, onClick: (() -> Unit)? = null,
) {
    val main = if (danger) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurface
    Row(modifier.fillMaxWidth().then(if (onClick != null) Modifier.clickable(enabled, role = Role.Button, onClick = onClick) else Modifier)
        .heightIn(min = 54.dp).padding(horizontal = Space.l, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.m)) {
        if (leading != null) leading()
        else if (icon != null) Icon(icon, null, Modifier.size(24.dp), tint = if (danger) main else iconTint)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
            Text(title, style = MaterialTheme.typography.bodyLarge, color = if (enabled) main else main.copy(alpha = 0.4f), maxLines = 2, overflow = TextOverflow.Ellipsis)
            if (!subtitle.isNullOrBlank()) Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = subtitleLines, overflow = TextOverflow.Ellipsis)
        }
        if (value != null) Text(value, Modifier.widthIn(max = 180.dp), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
            maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (trailing != null) trailing() else if (onClick != null && !danger) Chevron()
    }
}
@Composable internal fun ActionRow(label: String, subtitle: String? = null, action: () -> Unit) = ListRow(label, subtitle = subtitle, onClick = action)

@Composable internal fun SwitchRow(title: String, checked: Boolean, subtitle: String? = null, icon: ImageVector? = null, enabled: Boolean = true, onChange: (Boolean) -> Unit) {
    ListRow(title, Modifier.toggleable(checked, enabled = enabled, role = Role.Switch, onValueChange = onChange), subtitle, icon,
        enabled = enabled, subtitleLines = 4, trailing = { Switch(checked, null, enabled = enabled) })
}

@Composable internal fun Chevron() = Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, null, Modifier.size(20.dp), tint = MaterialTheme.colorScheme.outline)

// ---- Buttons and fields --------------------------------------------------------------------

/** The one main action of a screen or sheet. Full width by default; a list never gets one per row. */
@Composable internal fun PrimaryButton(text: String, modifier: Modifier = Modifier.fillMaxWidth(), enabled: Boolean = true, busy: Boolean = false,
    icon: ImageVector? = null, danger: Boolean = false, onClick: () -> Unit) {
    val colors = if (danger) ButtonDefaults.buttonColors(MaterialTheme.colorScheme.error, MaterialTheme.colorScheme.onError) else ButtonDefaults.buttonColors()
    Button(onClick, modifier.heightIn(min = 50.dp), enabled && !busy, shape = CircleShape, colors = colors) { ButtonLabel(text, busy, icon) }
}
@Composable internal fun SecondaryButton(text: String, modifier: Modifier = Modifier.fillMaxWidth(), enabled: Boolean = true, busy: Boolean = false,
    icon: ImageVector? = null, onClick: () -> Unit) {
    Button(onClick, modifier.heightIn(min = 50.dp), enabled && !busy, shape = CircleShape, colors = ButtonDefaults.buttonColors(
        MaterialTheme.colorScheme.surfaceContainer, MaterialTheme.colorScheme.onSurface)) { ButtonLabel(text, busy, icon) }
}
/** A short action inside a card or a banner. */
@Composable internal fun SmallButton(text: String, modifier: Modifier = Modifier, enabled: Boolean = true, busy: Boolean = false, prominent: Boolean = false,
    icon: ImageVector? = null, onClick: () -> Unit) {
    val c = MaterialTheme.colorScheme
    Button(onClick, modifier.heightIn(min = 36.dp), enabled && !busy, shape = CircleShape, contentPadding = PaddingValues(horizontal = 14.dp, vertical = 6.dp),
        colors = if (prominent) ButtonDefaults.buttonColors() else ButtonDefaults.buttonColors(c.primaryContainer, c.onPrimaryContainer)) {
        ButtonLabel(text, busy, icon, 16.dp)
    }
}
@Composable private fun ButtonLabel(text: String, busy: Boolean, icon: ImageVector?, size: Dp = 18.dp) {
    if (busy) { CircularProgressIndicator(Modifier.size(size), color = LocalContentColor.current, strokeWidth = 2.dp); Spacer(Modifier.width(Space.s)) }
    else if (icon != null) { Icon(icon, null, Modifier.size(size)); Spacer(Modifier.width(Space.s)) }
    Text(text, style = MaterialTheme.typography.labelLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
}

/** A filled text field with its name above it. `error` replaces the hint below. */
@Composable internal fun Field(value: String, onChange: (String) -> Unit, label: String, modifier: Modifier = Modifier, placeholder: String? = null,
    hint: String? = null, error: String? = null, enabled: Boolean = true, singleLine: Boolean = true, minLines: Int = 1, maxLines: Int = if (singleLine) 1 else 8,
    keyboard: KeyboardOptions = KeyboardOptions.Default, actions: KeyboardActions = KeyboardActions.Default,
    visual: androidx.compose.ui.text.input.VisualTransformation = androidx.compose.ui.text.input.VisualTransformation.None, trailing: (@Composable () -> Unit)? = null) {
    val c = MaterialTheme.colorScheme
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(label, Modifier.padding(horizontal = Space.xs).clearAndSetSemantics {}, style = MaterialTheme.typography.titleSmall, color = c.onSurfaceVariant)
        TextField(value, onChange, Modifier.fillMaxWidth().semantics { contentDescription = label }, enabled = enabled, isError = error != null,
            placeholder = placeholder?.let { { Text(it, color = c.outline) } }, singleLine = singleLine, minLines = minLines, maxLines = maxLines,
            keyboardOptions = keyboard, keyboardActions = actions, visualTransformation = visual, trailingIcon = trailing,
            shape = MaterialTheme.shapes.small, textStyle = MaterialTheme.typography.bodyLarge, colors = TextFieldDefaults.colors(
                focusedContainerColor = c.surfaceContainer, unfocusedContainerColor = c.surfaceContainer, disabledContainerColor = c.surfaceContainer,
                errorContainerColor = c.errorContainer, focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent,
                disabledIndicatorColor = Color.Transparent, errorIndicatorColor = Color.Transparent))
        (error ?: hint)?.let { Text(it, Modifier.padding(horizontal = Space.xs), style = MaterialTheme.typography.bodySmall,
            color = if (error != null) c.error else c.onSurfaceVariant) }
    }
}

@Composable internal fun SearchField(value: String, onChange: (String) -> Unit, placeholder: String, modifier: Modifier = Modifier, onSearch: () -> Unit = {}) {
    val c = MaterialTheme.colorScheme
    BasicTextField(value, onChange, modifier.fillMaxWidth().semantics { contentDescription = placeholder }, singleLine = true,
        textStyle = MaterialTheme.typography.bodyLarge.copy(color = c.onSurface), cursorBrush = SolidColor(c.primary),
        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search), keyboardActions = KeyboardActions(onSearch = { onSearch() }),
        decorationBox = { inner ->
            Row(Modifier.background(c.surfaceContainer, CircleShape).height(44.dp).padding(start = 14.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Rounded.Search, null, Modifier.size(20.dp), tint = c.onSurfaceVariant)
                Box(Modifier.weight(1f).padding(horizontal = 10.dp), contentAlignment = Alignment.CenterStart) {
                    if (value.isEmpty()) Text(placeholder, style = MaterialTheme.typography.bodyLarge, color = c.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    inner()
                }
                if (value.isNotEmpty()) IconButton({ onChange("") }, Modifier.size(44.dp)) {
                    Icon(Icons.Rounded.Cancel, stringResource(R.string.ui_clear), Modifier.size(18.dp), tint = c.onSurfaceVariant)
                }
            }
        })
}

/** Two to four exclusive choices in one control. */
@Composable internal fun <T> Segmented(options: List<Pair<T, String>>, selected: T, modifier: Modifier = Modifier, onSelect: (T) -> Unit) {
    val c = MaterialTheme.colorScheme
    Row(modifier.fillMaxWidth().background(c.surfaceContainer, CircleShape).padding(3.dp)) {
        options.forEach { (id, label) ->
            val on = id == selected
            Surface(selected = on, onClick = { onSelect(id) }, modifier = Modifier.weight(1f).semantics { role = Role.RadioButton }, shape = CircleShape,
                color = if (on) if (LocalDark.current) c.surfaceContainerHighest else c.surfaceContainerLowest else Color.Transparent,
                contentColor = if (on) c.onSurface else c.onSurfaceVariant, shadowElevation = if (on && !LocalDark.current) 1.dp else 0.dp) {
                Text(label, Modifier.heightIn(min = 38.dp).wrapContentHeight().padding(horizontal = Space.s), style = MaterialTheme.typography.labelLarge.copy(fontSize = 14.sp),
                    textAlign = TextAlign.Center, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

// ---- Status --------------------------------------------------------------------------------

@Composable internal fun StatusPill(value: String, tone: Tone = Tone.Neutral, icon: ImageVector? = null) {
    val t = tone.colors()
    Row(Modifier.background(t.container, CircleShape).padding(horizontal = Space.s, vertical = 3.dp).semantics(mergeDescendants = true) {},
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.xs)) {
        if (icon != null) Icon(icon, null, Modifier.size(12.dp), tint = t.content)
        Text(value, style = MaterialTheme.typography.labelMedium, color = t.content, maxLines = 1)
    }
}

/** Paid plans use the accent. */
@Composable internal fun PlanBadge(name: String, paid: Boolean) {
    val c = MaterialTheme.colorScheme
    Text(name, Modifier.background(if (paid) c.primary else c.surfaceContainerHigh, CircleShape).padding(horizontal = 9.dp, vertical = 3.dp),
        style = MaterialTheme.typography.labelMedium, color = if (paid) c.onPrimary else c.onSurfaceVariant)
}

/** A project's emoji, or a symbol, on a tinted tile. */
@Composable internal fun EmojiAvatar(emoji: String?, size: Dp = 42.dp, fallback: ImageVector = Icons.Rounded.Inventory2) {
    val c = MaterialTheme.colorScheme
    Box(Modifier.size(size).background(c.primaryContainer.copy(alpha = 0.75f), RoundedCornerShape(size * 0.27f)).clearAndSetSemantics {}, contentAlignment = Alignment.Center) {
        if (!emoji.isNullOrBlank()) Text(emoji, fontSize = (size.value * 0.5f).sp, lineHeight = (size.value * 0.6f).sp)
        else Icon(fallback, null, Modifier.size(size * 0.5f), tint = c.primary)
    }
}

@Composable internal fun Banner(text: String, tone: Tone = Tone.Info, modifier: Modifier = Modifier, icon: ImageVector = when (tone) {
    Tone.Danger, Tone.Warning -> Icons.Rounded.ErrorOutline; Tone.Success -> Icons.Rounded.CheckCircleOutline; else -> Icons.Rounded.Info
}, action: String? = null, onAction: () -> Unit = {}) {
    val t = tone.colors()
    Row(modifier.fillMaxWidth().background(t.container, MaterialTheme.shapes.small).padding(start = Space.m, end = if (action != null) Space.xs else Space.m)
        .heightIn(min = 44.dp).semantics { liveRegion = LiveRegionMode.Polite }, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Icon(icon, null, Modifier.size(20.dp), tint = t.content)
        Text(text, Modifier.weight(1f).padding(vertical = Space.s), style = MaterialTheme.typography.bodyMedium, color = t.content)
        if (action != null) TextButton(onAction) { Text(action, color = t.content, style = MaterialTheme.typography.labelLarge.copy(fontSize = 14.sp)) }
    }
}
@Composable internal fun ErrorPanel(@StringRes message: Int, action: (() -> Unit)? = null) =
    Banner(stringResource(message), Tone.Danger, action = action?.let { stringResource(R.string.ui_retry) }, onAction = { action?.invoke() })

/** Nothing here yet: an icon, a title, one sentence and, when there is one, the action that fixes it. */
@Composable internal fun EmptyState(icon: ImageVector, title: String, message: String? = null, modifier: Modifier = Modifier, action: String? = null, onAction: () -> Unit = {}) {
    val c = MaterialTheme.colorScheme
    Column(modifier.fillMaxWidth().padding(horizontal = Space.xxl, vertical = 48.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(Space.s)) {
        Icon(icon, null, Modifier.size(44.dp), tint = c.outline)
        Text(title, Modifier.padding(top = Space.s).semantics { heading() }, style = MaterialTheme.typography.titleLarge, textAlign = TextAlign.Center)
        if (message != null) Text(message, Modifier.widthIn(max = 360.dp), style = MaterialTheme.typography.bodyMedium, color = c.onSurfaceVariant, textAlign = TextAlign.Center)
        if (action != null) PrimaryButton(action, Modifier.padding(top = Space.m), onClick = onAction)
    }
}
@Composable internal fun EmptyPanel(@StringRes title: Int, @StringRes description: Int, modifier: Modifier = Modifier) =
    EmptyState(Icons.Rounded.Inbox, stringResource(title), stringResource(description), modifier)
@Composable internal fun FailedState(@StringRes message: Int, retry: () -> Unit) =
    EmptyState(Icons.Rounded.CloudOff, stringResource(R.string.ui_could_not_load), stringResource(message), action = stringResource(R.string.ui_retry), onAction = retry)

/** How much of a limit is used. Orange from 85 %, red when it is used up. */
@Composable internal fun UsageBar(fraction: Float, modifier: Modifier = Modifier) {
    val color = when { fraction >= 1f -> MaterialTheme.colorScheme.error; fraction >= 0.85f -> Color(0xFFE08A00); else -> MaterialTheme.colorScheme.primary }
    val track = MaterialTheme.colorScheme.surfaceContainerHigh
    Box(modifier.fillMaxWidth().height(6.dp).clip(CircleShape).drawBehind {
        drawRect(track)
        val width = size.width * fraction.coerceIn(0f, 1f)
        drawRoundRect(color, Offset.Zero, androidx.compose.ui.geometry.Size(width, size.height), androidx.compose.ui.geometry.CornerRadius(size.height / 2))
    })
}

/** Null when either side is unknown or unlimited: never draw a made-up empty or full bar. */
internal fun finiteRatio(used: Long?, limit: Long?): Float? =
    if (used == null || limit == null || used < 0 || limit <= 0) null
    else (used.toDouble() / limit.toDouble()).coerceIn(0.0, 1.0).toFloat()

// ---- Over the page -------------------------------------------------------------------------

/** A sheet from the bottom for choices and short forms. Dialogs are only for confirmations. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable internal fun Sheet(title: String?, close: () -> Unit, dismissible: Boolean = true, content: @Composable ColumnScope.() -> Unit) {
    val state = rememberModalBottomSheetState(skipPartiallyExpanded = true, confirmValueChange = { dismissible || it != SheetValue.Hidden })
    ModalBottomSheet({ if (dismissible) close() }, sheetState = state, containerColor = MaterialTheme.colorScheme.background,
        shape = RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp)) {
        Column(Modifier.fillMaxWidth().imePadding()) {
            if (title != null) Text(title, Modifier.padding(horizontal = Space.xl).padding(bottom = Space.m).semantics { heading() }, style = MaterialTheme.typography.titleLarge)
            content()
        }
    }
}

@Composable internal fun Confirm(title: String, message: String?, action: String, danger: Boolean = false, busy: Boolean = false, close: () -> Unit, confirm: () -> Unit) {
    AlertDialog({ if (!busy) close() }, title = { Text(title, style = MaterialTheme.typography.titleLarge) },
        text = message?.let { { Text(it, style = MaterialTheme.typography.bodyMedium) } }, containerColor = MaterialTheme.colorScheme.surfaceContainerLowest,
        confirmButton = { TextButton(confirm, enabled = !busy) { Text(action, color = if (danger) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.primary) } },
        dismissButton = { TextButton(close, enabled = !busy) { Text(stringResource(R.string.ui_cancel)) } })
}

/** The demo has no network and is always "online". */
internal val LocalOnline = staticCompositionLocalOf<Boolean?> { null }

/** Observe connectivity, not reachability of a specific API host. Request failures still show retry. */
@Composable internal fun online(): Boolean {
    LocalOnline.current?.let { return it }
    val context = LocalContext.current.applicationContext
    val cm = remember(context) { context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager }
    fun connected(): Boolean = cm.getNetworkCapabilities(cm.activeNetwork)?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true
    var active by remember(cm) { mutableStateOf(runCatching { connected() }.getOrDefault(true)) }
    DisposableEffect(cm) {
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) { active = true }
            override fun onLost(network: Network) { active = runCatching { connected() }.getOrDefault(false) }
        }
        val subscribed = runCatching { cm.registerDefaultNetworkCallback(cb) }.isSuccess
        onDispose { if (subscribed) cm.unregisterNetworkCallback(cb) }
    }
    return active
}

/** Code, diffs, logs and terminal keys read left to right in every language. */
@Composable internal fun LeftToRight(content: @Composable () -> Unit) =
    CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr, content = content)
