package ai.d1v.android.remote

import ai.d1v.android.data.D1vClient
import ai.d1v.android.ui.AccountRoutes
import ai.d1v.android.ui.LocalShell
import ai.d1v.android.ui.NavHost
import ai.d1v.android.ui.Route
import android.content.Context
import android.content.ContextWrapper
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import kotlinx.coroutines.delay

/** The remote daemon is selected explicitly. No messages enter the cloud project transcript. */
@Composable
fun RemoteScreen(client: D1vClient, hideTabs: (Boolean) -> Unit) {
    val account by client.accountIdentity.collectAsState()
    val id = account ?: return
    val context = LocalContext.current
    val substitute = LocalRemoteBackend.current
    val c = remember(client, id) { RemoteController(substitute?.invoke(id) ?: RelayBackend(context, client, id)) }
    // Account-lifetime only. Never store a remote conversation or scroll history on disk.
    val positions = remember(c) { linkedMapOf<Pair<String, String>, ScrollAnchor>() }
    DisposableEffect(c) {
        var base: Context? = context
        while (base is ContextWrapper && base !is ComponentActivity) base = base.baseContext
        val life = (base as? ComponentActivity)?.lifecycle
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP) c.suspendScreen()
            if (event == Lifecycle.Event.ON_START) c.resumeScreen()
        }
        life?.addObserver(observer)
        c.refresh()
        onDispose { life?.removeObserver(observer); c.close(); positions.clear() }
    }
    val inside = c.computer != null && c.pairing == null
    LaunchedEffect(inside) { hideTabs(inside) }
    DisposableEffect(Unit) { onDispose { hideTabs(false) } }
    // A computer that comes or goes shows up without a pull.
    LaunchedEffect(c, c.computer == null) { while (c.computer == null) { delay(20_000); c.refresh() } }

    // "Upgrade Plan" opens the plan page on this tab.
    val nav = LocalShell.current.nav
    if (!nav.atRoot) { NavHost(nav) { AccountRoutes(it) }; return }

    BackHandler(inside) { if (c.selected != null) c.leaveSession() else c.leaveHost() }
    Box(Modifier.fillMaxSize()) {
        if (inside) OpenComputer(c, positions)
        else {
            Computers(c) { nav.push(Route("account/plan")) }
            PairingSheet(c)
        }
    }
}
