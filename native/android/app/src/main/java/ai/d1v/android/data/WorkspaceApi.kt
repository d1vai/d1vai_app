package ai.d1v.android.data

import kotlinx.coroutines.flow.Flow

data class Account(val id: String, val name: String, val email: String)
data class Project(val id: String, val name: String, val summary: String, val status: String)
data class Organization(val id: String, val name: String)
data class Run(val id: String, val websocketUrl: String? = null, val handoff: String? = null, val turnId: String? = null)
data class ChatRow(
    val id: String, val role: String, val text: String, val createdAt: String = "",
    val sessionId: String? = null, val delta: Boolean = false, val terminal: Boolean = false,
)

/**
 * Any other D1V endpoint, bound to the account the screen was drawn for: a reply that arrives after
 * an account switch is dropped. Feature services (`ProjectAdmin`, `Billing`, …) are built on this,
 * so a new endpoint needs no change to the client. Paths start with `/api/`; put every id through
 * `Wire.segment`. Returns the unwrapped `data`: JSONObject, JSONArray, String, Number or null.
 */
interface AccountHttp {
    suspend fun call(method: String, path: String, query: Map<String, String> = emptyMap(), body: Any? = null): Any? =
        throw java.io.IOException("Not available")
    suspend fun upload(path: String, bytes: ByteArray, mime: String, filename: String, fields: Map<String, String> = emptyMap()): Any? =
        throw java.io.IOException("Not available")
}

/** Apple AuthService, ProjectService, and ChatService contracts; Android has no local execution. */
interface WorkspaceApi : AccountHttp {
    fun hasToken(): Boolean
    fun signOut()
    fun beginBrowserLogin(): String
    suspend fun completeBrowserLogin(callback: String)
    suspend fun requestCode(email: String)
    suspend fun loginPassword(email: String, password: String)
    suspend fun loginCode(email: String, code: String)
    suspend fun me(): Account
    suspend fun membership(): String
    suspend fun organizations(): List<Organization>
    suspend fun projects(organizationId: String? = null): List<Project>
    suspend fun createProject(name: String, prompt: String, organizationId: String? = null): String
    suspend fun files(projectId: String): List<String>
    suspend fun file(projectId: String, path: String): String
    suspend fun models(): List<String>
    suspend fun history(projectId: String, before: ChatRow? = null): List<ChatRow>
    suspend fun activeSession(projectId: String): Run?
    suspend fun execute(projectId: String, prompt: String, sessionId: String?, model: String?, engine: String): Run
    suspend fun cancel(sessionId: String)
    fun chatFrames(run: Run): Flow<ChatRow>
}
