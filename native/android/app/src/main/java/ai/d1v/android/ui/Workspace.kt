package ai.d1v.android.ui

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.annotation.StringRes
import androidx.compose.foundation.Image
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.view.WindowCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import ai.d1v.android.R
import ai.d1v.android.data.D1vClient
import ai.d1v.android.data.WorkspaceApi
import ai.d1v.android.remote.RemoteScreen
import ai.d1v.android.terminal.TerminalScreen
import ai.d1v.android.update.LocalUpdates
import ai.d1v.android.update.UpdateCenter
import ai.d1v.android.update.UpdateGate
import ai.d1v.android.update.UpdatePrompts
import kotlinx.coroutines.launch

/** The five tabs, in the order of the iPhone app. */
internal enum class Destination(@StringRes val label: Int, val icon: ImageVector, val selectedIcon: ImageVector) {
    Projects(R.string.ui_projects, Icons.Outlined.Layers, Icons.Rounded.Layers),
    Computers(R.string.ui_computers, Icons.Outlined.DesktopWindows, Icons.Rounded.DesktopWindows),
    Terminal(R.string.ui_terminal, Icons.Outlined.Terminal, Icons.Rounded.Terminal),
    Community(R.string.ui_community, Icons.Outlined.People, Icons.Rounded.People),
    Account(R.string.ui_account, Icons.Outlined.AccountCircle, Icons.Rounded.AccountCircle),
}

/** MainActivity delivers an updated revision only after its verified browser callback is processed. */
@Composable internal fun D1vApp(client: D1vClient, authRevision: Int = 0, authError: String? = null, updates: UpdateCenter? = null) {
    val context = LocalContext.current
    val accountIdentity by client.accountIdentity.collectAsStateWithLifecycle()
    CompositionLocalProvider(LocalUpdates provides updates) { WorkspaceRoot(client, authRevision, authError, { url ->
        val uri = Uri.parse(url)
        require(uri.scheme == "https" && uri.host in setOf("www.d1v.ai", "d1v.ai")) { "Unsupported browser destination" }
        context.startActivity(Intent(Intent.ACTION_VIEW, uri).addCategory(Intent.CATEGORY_BROWSABLE))
    }, accountIdentity = accountIdentity, terminal = { project -> TerminalScreen(client, project) }) { hideTabs -> RemoteScreen(client, hideTabs) } }
}

/**
 * `remote` is told whether to hide the tab bar while a computer is open; it keeps its own back stack
 * because leaving it also ends the connection.
 */
@Composable internal fun WorkspaceRoot(
    api: WorkspaceApi, authRevision: Int = 0, authError: String? = null,
    openBrowser: (String) -> Unit, accountIdentity: String? = null, start: Route? = null,
    terminal: @Composable (String?) -> Unit, remote: @Composable ((Boolean) -> Unit) -> Unit,
) {
    val context = LocalContext.current
    val prefs = remember(context) { context.getSharedPreferences("d1v_appearance", Context.MODE_PRIVATE) }
    var appearance by remember { mutableStateOf(prefs.getString("appearance", "system") ?: "system") }
    val dark = when (appearance) { "light" -> false; "dark" -> true; else -> isSystemInDarkTheme() }
    var epoch by remember { mutableIntStateOf(0) }
    val signedIn = if (api is D1vClient) accountIdentity != null else remember(api, epoch, authRevision) { api.hasToken() }
    SideEffect {
        var base: Context = context
        while (base is ContextWrapper && base !is Activity) base = base.baseContext
        if (base is Activity) WindowCompat.getInsetsController(base.window, base.window.decorView).apply {
            isAppearanceLightStatusBars = !dark
            isAppearanceLightNavigationBars = !dark
        }
    }
    D1vTheme(dark) {
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            UpdateGate {
                // All account-bound navigation, jobs and editable fields are discarded on logout.
                key(signedIn, accountIdentity, authRevision, epoch) {
                    Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Top)).imePadding()) {
                        if (!online()) Banner(stringResource(R.string.ui_offline), Tone.Warning, Modifier.padding(horizontal = Space.m, vertical = Space.xs), Icons.Rounded.CloudOff)
                        if (!signedIn) {
                            SignIn(api, openBrowser, authError, onSignedIn = { epoch++ })
                        } else {
                            // A stale gesture (or an already-suspended upload) can run before Compose
                            // processes an account switch. Bind all data capabilities to the identity
                            // that rendered this workspace, not whichever token is current at dispatch.
                            val scoped = remember(api, accountIdentity, authRevision) {
                                if (api is D1vClient) api.boundWorkspace(checkNotNull(accountIdentity)) else api
                            }
                            Tabs(scoped, appearance, { appearance = it; prefs.edit().putString("appearance", it).apply() },
                                openBrowser, { scoped.signOut(); epoch++ }, start, terminal, remote)
                        }
                    }
                }
            }
        }
    }
}

@Composable private fun Tabs(
    api: WorkspaceApi, appearance: String, setAppearance: (String) -> Unit, openBrowser: (String) -> Unit,
    signOut: () -> Unit, start: Route?, terminal: @Composable (String?) -> Unit, remote: @Composable ((Boolean) -> Unit) -> Unit,
) {
    var selected by rememberSaveable { mutableStateOf(Destination.entries.firstOrNull { it.name.equals(start?.name?.substringBefore('/'), true) } ?: Destination.Projects) }
    var organizationId by rememberSaveable { mutableStateOf<String?>(null) }
    var computerOpen by remember { mutableStateOf(false) }
    val navs = Destination.entries.associateWith { rememberNav(remember(it) { Route(it.name.lowercase()) }) }
    val nav = navs.getValue(selected)
    val snackbar = remember { SnackbarHostState() }
    val scope = rememberCoroutineScope()
    val noBrowser = stringResource(R.string.ui_error_browser)
    val say: (String) -> Unit = { text -> scope.launch { snackbar.currentSnackbarData?.dismiss(); snackbar.showSnackbar(text) } }
    val shell = Shell(api, nav, organizationId, { id -> if (id != organizationId) { organizationId = id; navs.getValue(Destination.Projects).popToRoot() } },
        appearance, setAppearance, signOut, { url -> if (runCatching { openBrowser(url) }.isFailure) say(noBrowser) }, say)
    // A screen opened directly (screenshots, and later links into the app).
    LaunchedEffect(Unit) {
        if (start != null && nav.atRoot && start.name.lowercase() != selected.name.lowercase()) nav.push(start)
    }
    // The computers screen handles Back itself while a computer is open.
    BackHandler(!nav.atRoot) { nav.pop() }
    BackHandler(nav.atRoot && selected != Destination.Projects && !(selected == Destination.Computers && computerOpen)) { selected = Destination.Projects }

    fun select(d: Destination) { if (d == selected) nav.popToRoot() else selected = d }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val wide = maxWidth >= 720.dp || (maxWidth >= 600.dp && maxHeight < 480.dp)
        val imeOpen = WindowInsets.ime.getBottom(LocalDensity.current) > 0
        val covered = !nav.atRoot || (selected == Destination.Computers && computerOpen)
        CompositionLocalProvider(LocalShell provides shell) {
            Row(Modifier.fillMaxSize()) {
                if (wide) SideBar(selected, ::select)
                Column(Modifier.weight(1f).fillMaxHeight()) {
                    Box(Modifier.weight(1f).fillMaxWidth()) {
                        when (selected) {
                            Destination.Computers -> remote { computerOpen = it }
                            else -> key(selected) { NavHost(nav) { route -> Screen(route, terminal) } }
                        }
                        SnackbarHost(snackbar, Modifier.align(Alignment.BottomCenter)) { data ->
                            Snackbar(Modifier.padding(Space.m), shape = MaterialTheme.shapes.small) { Text(data.visuals.message) }
                        }
                    }
                    if (!wide && !covered && !imeOpen) TabBar(selected, ::select)
                    else if (!imeOpen) Spacer(Modifier.windowInsetsBottomHeight(WindowInsets.navigationBars))
                }
            }
            // The terminal tab can be a live session, so it is not a place to interrupt.
            UpdatePrompts(idle = !covered && !imeOpen && selected != Destination.Terminal)
        }
    }
}

@Composable private fun TabBar(selected: Destination, select: (Destination) -> Unit) {
    val c = MaterialTheme.colorScheme
    HorizontalDivider(color = c.outlineVariant)
    NavigationBar(containerColor = c.surfaceContainerLow, tonalElevation = 0.dp) {
        Destination.entries.forEach { d ->
            NavigationBarItem(selected == d, { select(d) }, { Icon(if (selected == d) d.selectedIcon else d.icon, null, Modifier.size(24.dp)) },
                // Five labels on a 360 dp phone: 10 sp fits every language here, and still scales.
                label = { Text(stringResource(d.label), style = MaterialTheme.typography.labelSmall.copy(fontSize = 10.sp), maxLines = 1, softWrap = false, overflow = TextOverflow.Visible) },
                colors = NavigationBarItemDefaults.colors(selectedIconColor = c.primary, selectedTextColor = c.primary, indicatorColor = c.primaryContainer.copy(alpha = 0.7f),
                    unselectedIconColor = c.onSurfaceVariant, unselectedTextColor = c.onSurfaceVariant))
        }
    }
}

@Composable private fun SideBar(selected: Destination, select: (Destination) -> Unit) {
    val c = MaterialTheme.colorScheme
    Column(Modifier.width(212.dp).fillMaxHeight().verticalScroll(rememberScrollState()).padding(Space.m).navigationBarsPadding(), verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Row(Modifier.padding(start = Space.s, top = Space.s, bottom = Space.l), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            BrandMark(32.dp); Text("D1V", style = MaterialTheme.typography.titleLarge)
        }
        Destination.entries.forEach { d ->
            NavigationDrawerItem({ Text(stringResource(d.label), style = MaterialTheme.typography.bodyLarge, maxLines = 1, overflow = TextOverflow.Ellipsis) }, selected == d, { select(d) },
                icon = { Icon(if (selected == d) d.selectedIcon else d.icon, null, Modifier.size(22.dp)) }, modifier = Modifier.height(46.dp), shape = MaterialTheme.shapes.small,
                colors = NavigationDrawerItemDefaults.colors(selectedContainerColor = c.primaryContainer, selectedIconColor = c.onPrimaryContainer, selectedTextColor = c.onPrimaryContainer,
                    unselectedContainerColor = Color.Transparent, unselectedIconColor = c.onSurfaceVariant))
        }
    }
    VerticalDivider(color = c.outlineVariant)
}

/**
 * The first part of a route's name says which feature draws it; each feature has its own `…Routes`
 * function, so adding a screen touches only that feature. See DESIGN.md for the names.
 */
@Composable private fun Screen(route: Route, terminal: @Composable (String?) -> Unit) {
    when (route.name.substringBefore('/')) {
        "projects" -> ProjectsRoutes(route)
        "files" -> FilesRoutes(route)
        "project" -> ProjectRoutes(route)
        "data" -> ProjectDataRoutes(route)
        "chat" -> ChatRoutes(route)
        "community" -> CommunityRoutes(route)
        "account" -> AccountRoutes(route)
        "terminal" -> if (route.args.isEmpty()) terminal(null) else {
            val nav = LocalShell.current.nav
            Page(stringResource(R.string.ui_terminal), { nav.pop() }, route.arg(1)) { terminal(route.arg(0)) }
        }
    }
}

@Composable internal fun BrandMark(size: Dp = 56.dp) {
    // A pale tile keeps the dark portion of the logo legible in both themes.
    Surface(Modifier.size(size), RoundedCornerShape(size * .24f), Color(0xFFFCF8F1)) {
        Image(painterResource(R.mipmap.ic_launcher_foreground), contentDescription = null,
            // The launcher art leaves the wide margin launchers expect; here the tile is the margin.
            modifier = Modifier.fillMaxSize().scale(1.4f))
    }
}
