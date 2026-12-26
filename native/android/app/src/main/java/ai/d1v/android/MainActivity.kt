package ai.d1v.android

import android.app.Application
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.runtime.getValue
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import ai.d1v.android.data.D1vClient
import ai.d1v.android.ui.D1vApp
import ai.d1v.android.update.UpdateCenter
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    private val appState: AppState by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        // Rotation must not consume the one-shot authorization code twice.
        if (savedInstanceState == null) handle(intent) else intent?.data = null
        setContent {
            val completion by appState.completion.collectAsStateWithLifecycle()
            D1vApp(appState.client, authRevision = completion.first, authError = completion.second, updates = appState.updates)
        }
    }

    override fun onStart() {
        super.onStart()
        appState.updates?.foreground()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handle(intent)
    }

    private fun handle(source: Intent?) {
        val uri = source?.data ?: return
        if (source.action != Intent.ACTION_VIEW || uri.scheme != "d1vai" || uri.host != "login") return
        appState.completeLogin(uri.toString())
        // Do not retain the callback URI in Activity.getIntent() or saved navigation.
        source.data = null
    }
}

class AppState(app: Application) : AndroidViewModel(app) {
    val client = D1vClient(app)
    private val result = MutableStateFlow<Pair<Int, String?>>(0 to null)
    val completion = result.asStateFlow()
    /** Debug builds are signed differently and could not install one; tests stay off the network. */
    internal val updates = if (app.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0) null
        else UpdateCenter.create(app, viewModelScope)

    override fun onCleared() {
        client.close()
        super.onCleared()
    }

    fun completeLogin(callback: String) {
        viewModelScope.launch {
            try {
                client.completeBrowserLogin(callback)
                result.value = result.value.first + 1 to null
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                // Never echo an exception containing a callback URL, token or verifier.
                result.value = result.value.first + 1 to
                    getApplication<Application>().getString(R.string.auth_callback_failure)
            }
        }
    }
}
