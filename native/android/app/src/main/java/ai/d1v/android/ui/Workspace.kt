package ai.d1v.android.ui

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.app.Activity
import android.content.ContextWrapper
import androidx.compose.foundation.Image
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.ui.semantics.Role
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.sp
import androidx.core.view.WindowCompat
import ai.d1v.android.R
import ai.d1v.android.data.*
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import ai.d1v.android.remote.RemoteScreen
import ai.d1v.android.terminal.TerminalScreen

internal enum class Destination(val label: Int) { Projects(R.string.ui_projects), Computers(R.string.ui_computers), Terminal(R.string.ui_terminal), Community(R.string.ui_community), Account(R.string.ui_account) }

/** MainActivity delivers an updated revision only after its verified browser callback is processed. */
@Composable fun D1vApp(client: D1vClient, authRevision: Int = 0, authError: String? = null) {
    val context = LocalContext.current
    val accountIdentity by client.accountIdentity.collectAsStateWithLifecycle()
    WorkspaceRoot(client, authRevision, authError, { url ->
        val uri = Uri.parse(url)
        require(uri.scheme == "https" && uri.host in setOf("www.d1v.ai", "d1v.ai")) { "Unsupported browser destination" }
        context.startActivity(Intent(Intent.ACTION_VIEW, uri).addCategory(Intent.CATEGORY_BROWSABLE))
    }, accountIdentity = accountIdentity, terminal = { project -> TerminalScreen(client, project) }) { back -> RemoteScreen(client, back) }
}

@Composable internal fun WorkspaceRoot(
    api: WorkspaceApi, authRevision: Int = 0, authError: String? = null,
    openBrowser: (String) -> Unit, accountIdentity: String? = null, terminal: @Composable (String?) -> Unit, remote: @Composable (() -> Unit) -> Unit,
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
        Surface(Modifier.fillMaxSize()) {
            // All account-bound navigation, jobs and editable fields are discarded on logout.
            key(signedIn, accountIdentity, authRevision, epoch) {
                Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Top)).imePadding()) {
                    if (!online()) Surface(color = MaterialTheme.colorScheme.secondaryContainer, modifier=Modifier.fillMaxWidth()) {
                        Text(stringResource(R.string.ui_offline), Modifier.padding(horizontal=Space.l, vertical=Space.s),style=MaterialTheme.typography.bodySmall)
                    }
                    if (!signedIn) {
                        SignIn(api, openBrowser, authError, onSignedIn = { epoch++ })
                    } else {
                        // A stale gesture (or an already-suspended upload) can run before Compose
                        // processes an account switch. Bind all data capabilities to the identity
                        // that rendered this workspace, not whichever token is current at dispatch.
                        val scoped = remember(api, accountIdentity, authRevision) {
                            if (api is D1vClient) api.boundWorkspace(checkNotNull(accountIdentity)) else api
                        }
                        WorkspaceNavigation(scoped, appearance, { appearance = it; prefs.edit().putString("appearance", it).apply() },
                            openBrowser, { scoped.signOut(); epoch++ }, terminal, remote)
                    }
                }
            }
        }
    }
}

@Composable private fun WorkspaceNavigation(
    api: WorkspaceApi, appearance: String, setAppearance: (String) -> Unit, openBrowser: (String) -> Unit,
    signOut: () -> Unit, terminal: @Composable (String?) -> Unit, remote: @Composable (() -> Unit) -> Unit,
) {
    var selected by rememberSaveable { mutableStateOf(Destination.Projects) }
    var organizationId by rememberSaveable { mutableStateOf<String?>(null) }
    var projectId by rememberSaveable { mutableStateOf<String?>(null) }
    var projectName by rememberSaveable { mutableStateOf("") }
    var projectDescription by rememberSaveable { mutableStateOf("") }
    var projectStatus by rememberSaveable { mutableStateOf("") }
    fun pick(p: Project) { projectId=p.id; projectName=p.name; projectDescription=p.summary; projectStatus=p.status }
    val accountBack: () -> Unit = { selected=Destination.Projects }
    val destinations=Destination.entries.filter { it!=Destination.Community || api is CommunityCatalogApi }
    // The remote screen owns its own back stack, including disconnect-on-exit.
    BackHandler(selected == Destination.Account || selected == Destination.Terminal) { accountBack() }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val wide = maxWidth >= 720.dp || (maxWidth >= 600.dp && maxHeight < 480.dp)
        val imeOpen = WindowInsets.ime.getBottom(LocalDensity.current)>0
        val detail = selected == Destination.Projects && projectId != null
        val rootNav = !detail && selected != Destination.Computers
        Row(Modifier.fillMaxSize()) {
            if (wide) {
                NavigationRail(containerColor=MaterialTheme.colorScheme.surfaceContainerLow) {
                    Column(Modifier.weight(1f).verticalScroll(rememberScrollState()), horizontalAlignment=Alignment.CenterHorizontally) {
                        Spacer(Modifier.height(Space.l))
                        BrandMark(40.dp)
                        Text("D1V", fontWeight=FontWeight.Bold,style=MaterialTheme.typography.labelLarge,
                            modifier=Modifier.padding(top=Space.xs,bottom=Space.l))
                        destinations.forEach { d -> NavigationRailItem(selected==d, onClick={ selected=d },
                            icon={Mark(d)}, label={Text(stringResource(d.label),maxLines=2,overflow=TextOverflow.Ellipsis)}) }
                    }
                }
                VerticalDivider()
            }
            Column(Modifier.fillMaxSize()) {
                Box(Modifier.weight(1f).fillMaxWidth()) {
                    when (selected) {
                        Destination.Projects -> if (projectId == null) Projects(api, organizationId, {organizationId=it}, ::pick) else {
                            val p = Project(checkNotNull(projectId), projectName, projectDescription, projectStatus)
                            key(p.id) { ProjectWorkspace(api, p, openBrowser, { terminal(p.id) }) { projectId=null } }
                        }
                        Destination.Community -> if(api is CommunityCatalogApi) Community(api,accountBack) else Text(stringResource(R.string.ui_error_request))
                        Destination.Terminal -> Column { Heading(R.string.ui_terminal, back=accountBack); terminal(null) }
                        Destination.Computers -> remote(accountBack)
                        Destination.Account -> AccountScreen(api, appearance, setAppearance, openBrowser, signOut, organizationId) { organizationId=it;projectId=null;selected=Destination.Projects }
                    }
                }
                if (!wide && rootNav && !imeOpen) {
                    HorizontalDivider()
                    NavigationBar(containerColor=MaterialTheme.colorScheme.surfaceContainerLow, tonalElevation=0.dp) {
                    destinations.forEach { d -> NavigationBarItem(selected==d,onClick={selected=d},
                        icon={Mark(d)},label={
                            // Five destinations on a 360dp phone: preserve the full semantic
                            // label but avoid broken words. Large user font settings still scale.
                            Text(stringResource(d.label),style=MaterialTheme.typography.labelMedium.copy(fontSize=11.sp),
                                maxLines=1,softWrap=false,overflow=TextOverflow.Ellipsis)
                        },alwaysShowLabel=true) }
                    }
                } else if (wide || selected != Destination.Projects) Spacer(Modifier.windowInsetsBottomHeight(WindowInsets.navigationBars))
            }
        }
    }
}

@Composable internal fun BrandMark(size: Dp = 56.dp) {
    // Use the shipped bitmap foreground (not an unsupported adaptive-icon vector/AndroidView).
    // A pale tile keeps the dark portion of the logo legible in both themes.
    Surface(Modifier.size(size), shape = RoundedCornerShape(size * .24f), color = Color(0xFFFCF8F1),
        border=BorderStroke(1.dp,MaterialTheme.colorScheme.outlineVariant)) {
        Image(painterResource(R.mipmap.ic_launcher_foreground),contentDescription=null,modifier=Modifier.fillMaxSize())
    }
}

@Composable private fun AccountScreen(api: WorkspaceApi, appearance: String, setAppearance: (String)->Unit,
    openBrowser: (String)->Unit, signOut: ()->Unit, org:String?, selectWorkspace:(String?)->Unit) {
    var revision by remember { mutableIntStateOf(0) }
    var confirm by remember { mutableStateOf(false) }
    var browserError by remember { mutableStateOf(false) }
    Readable(Modifier.fillMaxSize()) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(Space.l),
            verticalArrangement=Arrangement.spacedBy(Space.l)) {
            Text(stringResource(R.string.ui_account), style=MaterialTheme.typography.headlineMedium,
                modifier=Modifier.semantics { heading() })
            val account = load(api,revision) { api.me() }
            GroupSurface {
                Content(account,{revision++}) { a ->
                    Row(Modifier.fillMaxWidth().padding(Space.l),verticalAlignment=Alignment.CenterVertically,
                        horizontalArrangement=Arrangement.spacedBy(Space.m)) {
                        Surface(Modifier.size(50.dp),shape=MaterialTheme.shapes.medium,
                            color=MaterialTheme.colorScheme.primaryContainer) {
                            Box(contentAlignment=Alignment.Center) {
                                Text((a.name.ifBlank { a.email }).take(1).uppercase(),style=MaterialTheme.typography.titleLarge,
                                    color=MaterialTheme.colorScheme.onPrimaryContainer)
                            }
                        }
                        Column(Modifier.weight(1f)) {
                            Text(a.name.ifBlank { a.email },style=MaterialTheme.typography.titleLarge)
                            if(a.name.isNotBlank()) Text(a.email,style=MaterialTheme.typography.bodySmall,color=MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
                if(api is AccountProfileApi) {
                    HorizontalDivider()
                    Column(Modifier.padding(Space.l),verticalArrangement=Arrangement.spacedBy(Space.s)) { AccountDetails(api) }
                }
            }
            SectionLabel(R.string.ui_plan)
            GroupSurface {
                Column(Modifier.padding(Space.l),verticalArrangement=Arrangement.spacedBy(Space.s)) {
                    if(api is AccountProfileApi) AccountUsage(api,revision,{revision++})
                    else Content(load(api,revision){api.membership()}, {revision++}) { plan -> Text(plan.ifBlank { "—" }) }
                }
            }
            SectionLabel(R.string.ui_organization)
            GroupSurface { Column(Modifier.padding(Space.l)) { OrgPicker(api,org,selectWorkspace) } }
            SectionLabel(R.string.ui_appearance)
            GroupSurface {
                Column(Modifier.padding(Space.m).selectableGroup(),verticalArrangement=Arrangement.spacedBy(Space.xs)) {
                    listOf("system" to R.string.ui_system,"light" to R.string.ui_light,"dark" to R.string.ui_dark).forEach { (mode,label) ->
                        Row(Modifier.fillMaxWidth().heightIn(min=48.dp).selectable(appearance==mode, role=Role.RadioButton,
                            onClick={setAppearance(mode)}).padding(horizontal=Space.s),verticalAlignment=Alignment.CenterVertically,
                            horizontalArrangement=Arrangement.spacedBy(Space.m)) {
                            RadioButton(appearance==mode,onClick=null)
                            Text(stringResource(label),style=MaterialTheme.typography.bodyLarge)
                        }
                    }
                }
            }
            SectionLabel(R.string.ui_settings)
            Text(stringResource(R.string.ui_advanced),style=MaterialTheme.typography.bodyMedium,color=MaterialTheme.colorScheme.onSurfaceVariant)
            if(browserError) ErrorPanel(R.string.ui_error_browser)
            GroupSurface {
                val links=listOf(R.string.ui_web to "https://www.d1v.ai/settings", R.string.ui_connected to "https://www.d1v.ai/settings?tab=github",
                    R.string.ui_pricing to "https://www.d1v.ai/pricing",R.string.ui_help to "https://www.d1v.ai/docs",R.string.ui_privacy to "https://www.d1v.ai/docs/privacy-policy")
                links.forEachIndexed { index,(label,url) ->
                    if(index>0) HorizontalDivider()
                    ActionRow(stringResource(label)){browserError=runCatching { openBrowser(url) }.isFailure}
                }
            }
            OutlinedButton(onClick={confirm=true}, modifier=Modifier.fillMaxWidth().heightIn(min=48.dp),
                colors=ButtonDefaults.outlinedButtonColors(contentColor=MaterialTheme.colorScheme.error)) { Text(stringResource(R.string.ui_sign_out)) }
            Spacer(Modifier.height(Space.s))
        }
    }
    if(confirm) AlertDialog(onDismissRequest={confirm=false}, title={Text(stringResource(R.string.ui_sign_out_confirm))},
        text={Text(stringResource(R.string.ui_sign_out_info))},
        confirmButton={TextButton(onClick={confirm=false;signOut()}){Text(stringResource(R.string.ui_sign_out))}},
        dismissButton={TextButton(onClick={confirm=false}){Text(stringResource(R.string.ui_cancel))}})
}
