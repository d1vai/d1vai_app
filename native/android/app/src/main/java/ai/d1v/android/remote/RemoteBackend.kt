package ai.d1v.android.remote

import ai.d1v.android.data.D1vClient
import ai.d1v.android.remote.crypto.RemoteCrypto
import android.content.Context
import android.os.Build
import androidx.compose.runtime.staticCompositionLocalOf
import java.security.MessageDigest
import kotlinx.coroutines.*
import org.json.JSONObject

internal data class ComputerList(val computers: List<Computer>, val limit: HostLimit?, /** Who to sign in as on the computer. */ val account: String)

/** What happens while one connection is opened and held. A callback throws when the screen has moved on. */
internal interface LinkEvents {
    /** This device holds no key for the computer: the computer has to allow it first. */
    fun pairing()
    fun code(code: String)
    fun securing()
    fun notify(rpc: Rpc, method: String, params: JSONObject)
    /** The encrypted connection is up. */
    suspend fun ready(rpc: Rpc)
}

/** The relay and the computers behind it, or the demo. */
internal interface RemoteBackend {
    fun signedIn(): Boolean
    suspend fun computers(): ComputerList
    suspend fun use(hostId: String)
    /** Returns or throws only when the connection is over. */
    suspend fun connect(host: Computer, events: LinkEvents)
    /** Drops the key pinned for this computer: it has to allow this device again. */
    suspend fun forget(hostId: String)
    /** The level the computer gave this device, to show in the list. */
    fun remember(hostId: String, access: Grant)
}

/** Replaced by the demo and the screenshot tests. */
internal val LocalRemoteBackend = staticCompositionLocalOf<((account: String) -> RemoteBackend)?> { null }

internal class RelayBackend(context: Context, client: D1vClient, account: String) : RemoteBackend {
    private val workspace = client.boundWorkspace(account)
    private val relay = Relay(client, account)
    private val appContext = context.applicationContext
    private val levels = appContext.getSharedPreferences("remote.access.v1", Context.MODE_PRIVATE)
    // Pairing belongs to an account, not to a particular expiring login token.
    private var trusted: Pair<String, TrustStore>? = null
    private var label = ""

    override fun signedIn() = workspace.hasToken()

    private suspend fun trust(): Pair<String, TrustStore> = trusted ?: workspace.me().let { user ->
        require(user.id.isNotBlank())
        label = user.email.ifBlank { user.name }
        (user.id to TrustStore(appContext, user.id)).also { trusted = it }
    }

    override suspend fun computers(): ComputerList {
        val list = relay.hosts()
        val (userId, trust) = trust()
        val computers = withContext(Dispatchers.IO) {
            list.hosts.map { host ->
                val allowed = runCatching { trust.pin(host.id)?.let { MessageDigest.isEqual(host.key.bytes64(), it) } == true }.getOrDefault(false)
                val level = levels.getString("$userId:${host.id}", null)
                host.copy(allowed = allowed, access = if (allowed) Grant.entries.firstOrNull { it.wire == level } else null)
            }
        }
        return ComputerList(computers, list.limit, label)
    }

    override suspend fun use(hostId: String) = relay.use(hostId)

    override suspend fun connect(host: Computer, events: LinkEvents) = coroutineScope {
        val (_, trust) = trust()
        val key = withContext(Dispatchers.IO) { trust.identity() }
        var wire: Wire? = null
        var daemon: Daemon? = null
        try {
            val device = RemoteCrypto.id(RemoteCrypto.publicKey(key))
            relay.register(device)
            ensureActive()
            val socket = relay.connect(host.id, device, this); wire = socket
            var pinned = withContext(Dispatchers.IO) { trust.pin(host.id) }
            val newPair = pinned == null
            if (pinned == null) {
                events.pairing()
                val paired = pair(socket, key, host, Build.MODEL.orEmpty()) { events.code(it) }
                ensureActive()
                pinned = paired
            }
            ensureActive()
            if (!MessageDigest.isEqual(host.key.bytes64(), pinned)) throw RemoteFailure("changed_key")
            events.securing()
            val verified = requireNotNull(pinned)
            val sessionRpc = Daemon(socket, secure(socket, key, verified, host.id)); daemon = sessionRpc
            // An unauthenticated approval on the relay alone is not evidence of host key possession.
            ensureActive()
            if (newPair) withContext(Dispatchers.IO) { trust.remember(host.id, verified) }
            val reader = launch { sessionRpc.read { method, params -> events.notify(sessionRpc, method, params) } }
            events.ready(sessionRpc)
            reader.join()
        } finally {
            key.fill(0); daemon?.close(); wire?.close()
        }
    }

    override suspend fun forget(hostId: String) {
        val (userId, trust) = trusted ?: return
        levels.edit().remove("$userId:$hostId").apply()
        withContext(Dispatchers.IO) { trust.forget(hostId) }
    }

    override fun remember(hostId: String, access: Grant) {
        val userId = trusted?.first ?: return
        levels.edit().putString("$userId:$hostId", access.wire).apply()
    }
}
