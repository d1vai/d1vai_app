package ai.d1v.android.ui

import androidx.compose.animation.*
import androidx.compose.animation.core.tween
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.platform.LocalContext
import ai.d1v.android.data.WorkspaceApi
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel

/** A screen by name with its ids. Plain strings, so the stack survives process death. Never put secrets here. */
internal data class Route(val name: String, val args: List<String> = emptyList()) {
    constructor(name: String, vararg args: String) : this(name, args.toList())
    fun arg(index: Int) = args.getOrElse(index) { "" }
}

/** One screen on the stack: what it has loaded stays while other screens cover it. */
@Stable internal class Entry(val route: Route, val id: Int) {
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    val kept = mutableMapOf<Any, Any>()
    private val stale = mutableSetOf<Any>()
    fun markStale() { stale.addAll(kept.keys) }
    fun takeStale(key: Any) = stale.remove(key)
}
internal val LocalEntry = staticCompositionLocalOf<Entry?> { null }

@Stable internal class Nav(saved: List<Route>, private val rootRoute: Route) {
    private var serial = 0
    val stack = mutableStateListOf<Entry>().apply { (listOf(rootRoute) + saved).forEach { add(Entry(it, serial++)) } }
    val top get() = stack.last()
    val atRoot get() = stack.size == 1
    var forward by mutableStateOf(true); private set

    fun push(route: Route) { if (top.route != route) { forward = true; stack += Entry(route, serial++) } }
    fun push(name: String, vararg args: String) = push(Route(name, *args))
    /** `changed`: something was saved or deleted, so the screens below read their data again. */
    fun pop(changed: Boolean = false) {
        if (changed) stack.forEach(Entry::markStale)
        if (stack.size > 1) { forward = false; stack.removeAt(stack.lastIndex).scope.cancel() }
    }
    fun replace(route: Route) { forward = true; val old = stack.removeAt(stack.lastIndex); old.scope.cancel(); stack += Entry(route, serial++) }
    fun popToRoot() { while (stack.size > 1) pop() }
    fun changed() = stack.forEach { if (it !== top) it.markStale() }
    fun close() = stack.forEach { it.scope.cancel() }
}

@Composable internal fun rememberNav(root: Route): Nav {
    val saver = remember(root) { Saver<Nav, ArrayList<ArrayList<String>>>(
        save = { nav -> ArrayList(nav.stack.drop(1).map { ArrayList(listOf(it.route.name) + it.route.args) }) },
        restore = { list -> Nav(list.map { Route(it.first(), it.drop(1)) }, root) }) }
    val nav = rememberSaveable(root, saver = saver) { Nav(emptyList(), root) }
    DisposableEffect(nav) { onDispose { nav.close() } }
    return nav
}

/** Shows the top of the stack; `rememberSaveable` state of the screens below is kept. */
@Composable internal fun NavHost(nav: Nav, content: @Composable (Route) -> Unit) {
    val holder = rememberSaveableStateHolder()
    AnimatedContent(nav.top, transitionSpec = {
        val sign = if (nav.forward) 1 else -1
        (slideInHorizontally(tween(240)) { sign * it / 6 } + fadeIn(tween(180))) togetherWith
            (slideOutHorizontally(tween(240)) { -sign * it / 8 } + fadeOut(tween(120)))
    }, contentKey = { it.id }, label = "screen") { entry ->
        holder.SaveableStateProvider(entry.id) {
            CompositionLocalProvider(LocalEntry provides entry) { content(entry.route) }
        }
        DisposableEffect(entry) { onDispose { if (entry !in nav.stack) holder.removeState(entry.id) } }
    }
}

/** What every signed-in screen may use. `LocalShell.current` in a screen, never in a component. */
@Stable internal class Shell(
    val api: WorkspaceApi, val nav: Nav, val organizationId: String?, val selectOrganization: (String?) -> Unit,
    val appearance: String, val setAppearance: (String) -> Unit, val signOut: () -> Unit,
    /** https pages of d1v.ai in the browser, for what only the website can do. */
    val openWeb: (String) -> Unit,
    /** A short confirmation over the content ("Copied", "Saved"). Errors stay next to what failed. */
    val say: (String) -> Unit,
)
internal val LocalShell = staticCompositionLocalOf<Shell> { error("No signed-in shell") }

/** Any http(s) or mailto link, in the user's browser. False when nothing can open it. */
@Composable internal fun rememberLinkOpener(): (String) -> Boolean {
    val context = LocalContext.current
    return remember(context) { { url ->
        val uri = android.net.Uri.parse(url.trim())
        uri.scheme?.lowercase() in setOf("https", "http", "mailto") &&
            runCatching { context.startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW, uri)) }.isSuccess
    } }
}
