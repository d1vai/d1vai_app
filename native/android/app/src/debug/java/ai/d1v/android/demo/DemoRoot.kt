package ai.d1v.android.demo

import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import ai.d1v.android.data.D1vClient
import ai.d1v.android.remote.LocalRemoteBackend
import ai.d1v.android.remote.RemoteScreen
import ai.d1v.android.terminal.TerminalScreen
import ai.d1v.android.ui.LocalOnline
import ai.d1v.android.ui.Route
import ai.d1v.android.ui.WorkspaceRoot

@Composable internal fun DemoRoot(client: D1vClient, route: Route?) {
    val account by client.accountIdentity.collectAsStateWithLifecycle()
    val given = LocalRemoteBackend.current
    val computers = remember { DemoRemote() }
    CompositionLocalProvider(LocalOnline provides true, LocalRemoteBackend provides (given ?: { computers })) { WorkspaceRoot(client, openBrowser = {}, accountIdentity = account, start = route, terminal = { TerminalScreen(client, it) }) { hideTabs -> RemoteScreen(client, hideTabs) } }
}
