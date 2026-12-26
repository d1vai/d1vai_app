package ai.d1v.android.remote

import ai.d1v.android.R
import ai.d1v.android.ui.*
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay

/** Waiting for the computer to let this device in. */
@Composable internal fun PairingSheet(c: RemoteController) {
    val host = c.computer ?: return
    val state = c.pairing ?: return
    if (state is Pairing.Approved) LaunchedEffect(Unit) { delay(800); c.finishPairing() }
    Sheet(null, { if (c.pairing is Pairing.Approved) c.finishPairing() else c.leaveHost() }) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = Space.xl).padding(bottom = Space.xl),
            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(Space.l)) {
            val colors = MaterialTheme.colorScheme
            val (icon, tint) = when (state) {
                is Pairing.Approved -> Icons.Rounded.CheckCircleOutline to colors.tertiary
                is Pairing.Failed -> Icons.Rounded.ErrorOutline to colors.error
                else -> computerIcon(host.name, host.platform) to colors.primary
            }
            Icon(icon, null, Modifier.size(56.dp), tint = tint)
            Text(host.name, style = MaterialTheme.typography.headlineSmall, textAlign = TextAlign.Center)
            when (state) {
                Pairing.Connecting -> Waiting(stringResource(R.string.remote_connecting))
                is Pairing.Code -> PairingPanel(state.code, host.name, c::leaveHost)
                is Pairing.Approved -> Text(stringResource(R.string.remote_allowed_done, stringResource(state.access.label())),
                    Modifier.fillMaxWidth(), style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center)
                is Pairing.Failed -> {
                    Text(stringResource(reasonText(state.reason)), style = MaterialTheme.typography.bodyLarge,
                        color = colors.onSurfaceVariant, textAlign = TextAlign.Center)
                    PrimaryButton(stringResource(R.string.ui_retry), onClick = c::retry)
                }
            }
            if (state !is Pairing.Approved && state !is Pairing.Code)
                SecondaryButton(stringResource(R.string.remote_cancel_pair), onClick = c::leaveHost)
        }
    }
}

@Composable private fun Waiting(label: String) {
    Row(Modifier.semantics { liveRegion = LiveRegionMode.Polite }, verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Space.m)) {
        CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
        Text(label, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** The six digits both screens show until the owner answers on the computer. */
@Composable internal fun PairingPanel(code: String?, name: String = "", onCancel: () -> Unit) {
    Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(Space.l)) {
        if (code != null) {
            val spoken = stringResource(R.string.remote_code_label, code.toList().joinToString(" "))
            Box(Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.surfaceContainerLowest, MaterialTheme.shapes.medium)
                .padding(vertical = Space.xl).clearAndSetSemantics { contentDescription = spoken }, contentAlignment = Alignment.Center) {
                Text(code.chunked(3).joinToString(" "), fontSize = 46.sp, lineHeight = 56.sp, fontFamily = FontFamily.Monospace,
                    fontWeight = FontWeight.SemiBold, maxLines = 1, softWrap = false)
            }
            if (name.isNotEmpty()) Text(stringResource(R.string.remote_check_code, name), style = MaterialTheme.typography.bodyLarge, textAlign = TextAlign.Center)
        }
        Waiting(stringResource(R.string.remote_wait_approval))
        SecondaryButton(stringResource(R.string.remote_cancel_pair), onClick = onCancel)
    }
}
