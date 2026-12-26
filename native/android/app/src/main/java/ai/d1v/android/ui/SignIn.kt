package ai.d1v.android.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Language
import androidx.compose.material.icons.rounded.OpenInBrowser
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import ai.d1v.android.R
import ai.d1v.android.data.WorkspaceApi

private const val TERMS_URL = "https://www.d1v.ai/docs/terms-of-use"
private const val PRIVACY_URL = "https://www.d1v.ai/docs/privacy-policy"

/**
 * The sign-in screen: one primary action that continues in the browser, and email as a quiet
 * alternative in a sheet. Provider buttons are not shown: the browser page offers them.
 */
@Composable internal fun SignIn(api: WorkspaceApi, browser: (String) -> Unit, callbackError: String?, onSignedIn: () -> Unit) {
    val callbackText = if (callbackError.isNullOrBlank()) null else stringResource(R.string.signin_callback_failed)
    val browserFailed = stringResource(R.string.ui_error_browser)
    var error by remember(callbackText) { mutableStateOf(callbackText) }
    var waiting by remember { mutableStateOf(false) }
    var emailOpen by rememberSaveable { mutableStateOf(false) }
    // A callback (or its error) ends the wait in the browser.
    LaunchedEffect(callbackError) { waiting = false }

    fun openLink(url: String) {
        if (runCatching { browser(url) }.isFailure) error = browserFailed
    }

    Box(Modifier.fillMaxSize().navigationBarsPadding(), contentAlignment = Alignment.Center) {
        Column(
            Modifier.widthIn(max = 460.dp).fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = Space.xl, vertical = Space.xxl),
            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(Space.xl),
        ) {
            BrandMark(96.dp)
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(Space.s)) {
                Text(stringResource(R.string.signin_title), Modifier.semantics { heading() },
                    style = MaterialTheme.typography.headlineLarge, textAlign = TextAlign.Center)
                Text(stringResource(R.string.signin_subtitle), style = MaterialTheme.typography.bodyLarge,
                    color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
            }
            Column(Modifier.fillMaxWidth().padding(top = Space.m), verticalArrangement = Arrangement.spacedBy(Space.m)) {
                error?.let { Banner(it, Tone.Danger) }
                if (waiting) {
                    Banner(stringResource(R.string.signin_waiting), Tone.Info, icon = Icons.Rounded.OpenInBrowser)
                    SecondaryButton(stringResource(R.string.ui_cancel)) { waiting = false }
                } else {
                    PrimaryButton(stringResource(R.string.signin_continue_d1v), icon = Icons.Rounded.Language) {
                        error = null
                        waiting = runCatching { browser(api.beginBrowserLogin()) }.isSuccess
                        if (!waiting) error = browserFailed
                    }
                }
                TextButton(onClick = { emailOpen = true }, enabled = !waiting, modifier = Modifier.align(Alignment.CenterHorizontally)) {
                    Text(stringResource(R.string.signin_email_option), style = MaterialTheme.typography.labelLarge)
                }
            }
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(Space.xs)) {
                Text(stringResource(R.string.signin_terms_caption), style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
                Row(horizontalArrangement = Arrangement.Center) {
                    TextButton(onClick = { openLink(TERMS_URL) }) { Text(stringResource(R.string.signin_terms), style = MaterialTheme.typography.labelMedium) }
                    TextButton(onClick = { openLink(PRIVACY_URL) }) { Text(stringResource(R.string.signin_privacy), style = MaterialTheme.typography.labelMedium) }
                }
            }
        }
    }
    if (emailOpen) SignInEmailSheet(api, onClose = { emailOpen = false }, onSignedIn = onSignedIn)
}
