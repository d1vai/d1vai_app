package ai.d1v.android.demo

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import ai.d1v.android.ui.Route
import ai.d1v.android.ui.WorkspaceRoot

/**
 * The demo on a device: `adb shell am start -n <package>/ai.d1v.android.demo.DemoActivity
 * --es route project --esa args atlas,Atlas`. `--ez signedOut true` shows the sign-in screen.
 */
class DemoActivity : ComponentActivity() {
    private val client by lazy { Demo.standard().client(signedIn = !intent.getBooleanExtra("signedOut", false)) }
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val route = intent.getStringExtra("route")?.let { Route(it, intent.getStringArrayExtra("args")?.toList().orEmpty()) }
        setContent { DemoRoot(client, route) }
    }
}
