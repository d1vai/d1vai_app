package ai.d1v.android.ui

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.widget.ImageView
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
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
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
    MaterialTheme(colorScheme = if (dark) darkColorScheme(primary=Color(0xFFFFCB74), secondary=Color(0xFFDAC3A2))
        else lightColorScheme(primary=Color(0xFF794B05), secondary=Color(0xFF705E45))) {
        Surface(Modifier.fillMaxSize()) {
            // All account-bound navigation, jobs and editable fields are discarded on logout.
            key(signedIn, accountIdentity, authRevision, epoch) {
                Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Top))) {
                    if (!online()) Surface(color = MaterialTheme.colorScheme.secondaryContainer, modifier=Modifier.fillMaxWidth()) {
                        Text(stringResource(R.string.ui_offline), Modifier.padding(horizontal=16.dp, vertical=8.dp))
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
        val wide = maxWidth >= 720.dp
        val detail = selected == Destination.Projects && projectId != null
        val rootNav = !detail && selected != Destination.Computers
        Row(Modifier.fillMaxSize()) {
            if (wide) NavigationRail {
                Spacer(Modifier.height(16.dp))
                Text("D1V", fontWeight=FontWeight.Bold, style=MaterialTheme.typography.titleLarge)
                Spacer(Modifier.height(24.dp))
                destinations.forEach { d -> NavigationRailItem(selected==d, onClick={ selected=d },
                    icon={Mark(d)}, label={Text(stringResource(d.label))}) }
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
                if (!wide && rootNav) NavigationBar {
                    destinations.forEach { d -> NavigationBarItem(selected==d,onClick={selected=d},
                        icon={Mark(d)},label={Text(stringResource(d.label))}) }
                } else if (wide || selected != Destination.Projects) Spacer(Modifier.windowInsetsBottomHeight(WindowInsets.navigationBars))
            }
        }
    }
}

@Composable internal fun BrandMark() {
    AndroidView(factory = { ctx -> ImageView(ctx).apply {
        setImageDrawable(ctx.packageManager.getApplicationIcon(ctx.applicationInfo))
        importantForAccessibility = android.view.View.IMPORTANT_FOR_ACCESSIBILITY_NO
    } }, modifier = Modifier.size(56.dp))
}

@Composable private fun AccountScreen(api: WorkspaceApi, appearance: String, setAppearance: (String)->Unit,
    openBrowser: (String)->Unit, signOut: ()->Unit, org:String?, selectWorkspace:(String?)->Unit) {
    var revision by remember { mutableIntStateOf(0) }
    var confirm by remember { mutableStateOf(false) }
    var browserError by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement=Arrangement.spacedBy(12.dp)) {
        Text(stringResource(R.string.ui_account), style=MaterialTheme.typography.headlineMedium)
        val account = load(api,revision) { api.me() }
        Content(account,{revision++}) { a ->
            ListItem(headlineContent={Text(a.name.ifBlank { a.email })}, supportingContent={Text(a.email)}, leadingContent={BrandMark()})
        }
        if(api is AccountProfileApi) AccountDetails(api)
        HorizontalDivider()
        Text(stringResource(R.string.ui_organization), style=MaterialTheme.typography.titleMedium)
        OrgPicker(api,org,selectWorkspace)
        HorizontalDivider()
        Text(stringResource(R.string.ui_plan), style=MaterialTheme.typography.titleMedium)
        if(api is AccountProfileApi) AccountUsage(api,revision,{revision++})
        else Content(load(api,revision){api.membership()}, {revision++}) { plan -> Text(plan.ifBlank { "—" }) }
        HorizontalDivider()
        Text(stringResource(R.string.ui_appearance), style=MaterialTheme.typography.titleMedium)
        Row(horizontalArrangement=Arrangement.spacedBy(6.dp)) {
            listOf("system" to R.string.ui_system,"light" to R.string.ui_light,"dark" to R.string.ui_dark).forEach { (mode,label) ->
                FilterChip(appearance==mode, {setAppearance(mode)}, label={Text(stringResource(label))})
            }
        }
        HorizontalDivider()
        Text(stringResource(R.string.ui_advanced),style=MaterialTheme.typography.bodyMedium)
        if(browserError) ErrorPanel(R.string.ui_error_browser)
        listOf(R.string.ui_web to "https://www.d1v.ai/settings", R.string.ui_connected to "https://www.d1v.ai/settings?tab=github", R.string.ui_pricing to "https://www.d1v.ai/pricing", R.string.ui_help to "https://www.d1v.ai/docs",
            R.string.ui_privacy to "https://www.d1v.ai/docs/privacy-policy").forEach { (label,url) ->
            TextButton(onClick={ browserError=runCatching { openBrowser(url) }.isFailure }){Text(stringResource(label))}
        }
        OutlinedButton(onClick={confirm=true}) { Text(stringResource(R.string.ui_sign_out)) }
    }
    if(confirm) AlertDialog(onDismissRequest={confirm=false}, title={Text(stringResource(R.string.ui_sign_out_confirm))},
        text={Text(stringResource(R.string.ui_sign_out_info))},
        confirmButton={TextButton(onClick={confirm=false;signOut()}){Text(stringResource(R.string.ui_sign_out))}},
        dismissButton={TextButton(onClick={confirm=false}){Text(stringResource(R.string.ui_cancel))}})
}
