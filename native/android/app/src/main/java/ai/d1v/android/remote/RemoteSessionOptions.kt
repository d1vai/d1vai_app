package ai.d1v.android.remote

import android.app.Activity
import android.app.KeyguardManager
import android.content.Context
import android.os.SystemClock
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp

/** Authenticate each switch into full access, never remember an approval across sessions or devices. */
@Composable
internal fun SessionOptions(c: RemoteController) {
    val context = LocalContext.current
    var chooser by remember(c, c.computer?.id, c.selected) { mutableStateOf("") }
    var choice by remember(c, c.computer?.id, c.selected) { mutableStateOf<ModelOption?>(null) }
    var request by remember(c, c.computer?.id, c.selected) { mutableLongStateOf(0L) }
    var confirmedAt by remember(c, c.computer?.id, c.selected) { mutableLongStateOf(0L) }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        val at = request; request = 0
        if (result.resultCode == Activity.RESULT_OK && at > 0 && SystemClock.elapsedRealtime() - at <= 90_000) {
            confirmedAt = SystemClock.elapsedRealtime(); chooser = "confirm"
        }
    }
    var menu by remember(c, c.computer?.id, c.selected) { mutableStateOf(false) }
    Box {
        TextButton(onClick = { menu = true }, enabled = c.mayWrite && !c.busy) { Text(tr("Session settings")) }
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
            DropdownMenuItem(text = { Text(tr("Model")) }, enabled = c.mayWrite && !c.busy && c.options.isNotEmpty(),
                onClick = { menu = false; chooser = "model" })
            DropdownMenuItem(text = { Text(tr("Permission mode")) }, enabled = c.mayWrite && !c.busy,
                onClick = { menu = false; chooser = "permissions" })
            DropdownMenuItem(text = { Text(tr("Archive")) }, enabled = c.mayWrite && !c.busy,
                onClick = { menu = false; chooser = "archive" })
        }
    }
    if (chooser.isNotEmpty()) AlertDialog(
        onDismissRequest = { chooser = ""; request = 0; confirmedAt = 0 },
        title = { Text(tr(when (chooser) {
            "model" -> "Choose model"; "effort" -> "Reasoning effort"; "confirm" -> "Enable Bypass Permissions?"
            "unavailable" -> "Device lock required"; "archive" -> "Archive this session?"; else -> "Permission mode"
        })) },
        text = {
            Column(Modifier.heightIn(max = 380.dp).verticalScroll(rememberScrollState())) {
                when (chooser) {
                    "model" -> c.options.forEach { item ->
                        TextButton(onClick = { choice = item
                            if (item.effort) chooser = "effort" else { chooser = ""; c.changeModel(item, null) } }) { Text(item.name) }
                    }
                    "effort" -> listOf("default", "low", "medium", "high").forEach { effort ->
                        TextButton(onClick = { chooser = ""; choice?.let { c.changeModel(it, effort.takeUnless { e -> e == "default" }) } }) { Text(tr(effort)) }
                    }
                    "permissions" -> {
                        listOf("read_only" to "Read Only", "ask" to "Ask", "accept_edits" to "Accept Edits").forEach { (wire, label) ->
                            TextButton(onClick = { chooser = ""; c.changePreset(wire) }) { Text(tr(label)) }
                        }
                        TextButton(enabled = c.grant == Grant.FULL, onClick = {
                            val manager = context.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
                            @Suppress("DEPRECATION")
                            val intent = if (manager?.isDeviceSecure == true)
                                manager.createConfirmDeviceCredentialIntent(context.getString(ai.d1v.android.R.string.remote_auth_title), context.getString(ai.d1v.android.R.string.remote_auth_prompt)) else null
                            if (intent == null) chooser = "unavailable"
                            else {
                                request = SystemClock.elapsedRealtime(); chooser = ""
                                try { launcher.launch(intent) } catch (_: android.content.ActivityNotFoundException) { request = 0; chooser = "unavailable" }
                            }
                        }) { Text(tr("Bypass Permissions")) }
                    }
                    "confirm" -> Text(tr("This session may edit files and run commands on your paired computer without asking. Enable only for the current session."))
                    "unavailable" -> Text(tr("Set a PIN, pattern or password before using this mode. Nothing has changed."))
                    "archive" -> Text(tr("The session will no longer appear in the active list on your computer."))
                }
            }
        },
        confirmButton = { if (chooser == "archive") TextButton(enabled = c.mayWrite, onClick = { chooser = ""; c.archive() }) { Text(tr("Archive")) }
            else if (chooser == "confirm") TextButton(enabled = c.mayWrite && c.grant == Grant.FULL, onClick = {
            val at = confirmedAt; confirmedAt = 0; chooser = ""
            if (at > 0 && SystemClock.elapsedRealtime() - at <= 60_000) c.changePreset("full_access", ownerConfirmed = true)
        }) { Text(tr("Enable for this session")) } },
        dismissButton = { TextButton(onClick = { chooser = ""; request = 0; confirmedAt = 0 }) { Text(tr("Cancel")) } }
    )
}
