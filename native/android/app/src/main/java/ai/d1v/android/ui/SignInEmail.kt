package ai.d1v.android.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Visibility
import androidx.compose.material.icons.rounded.VisibilityOff
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusDirection
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import ai.d1v.android.R
import ai.d1v.android.data.ApiFailure
import ai.d1v.android.data.WorkspaceApi
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private enum class EmailStep { Address, Code, Password }

/** The address rule of the iPhone sheet: one @, a dot in the domain, and no dot at its end. */
internal fun isPlausibleEmail(raw: String): Boolean {
    val parts = raw.trim().split("@")
    return parts.size == 2 && parts[0].isNotEmpty() && parts[1].contains('.') && !parts[1].endsWith('.')
}

/** A code is at least four characters once its spaces are trimmed. */
internal fun codeLooksComplete(code: String): Boolean = code.trim().length >= 4

/** Seconds until a new code may be requested, rounded up as the iPhone countdown shows them. */
internal fun resendSecondsLeft(deadline: Long, now: Long): Int =
    ((deadline - now + 999) / 1000).coerceAtLeast(0L).toInt()

/** The server's own reason for a rejected request, when it is one the user can act on. */
internal fun serverReason(e: Exception): String? {
    val failure = e as? ApiFailure ?: return null
    if (failure.status !in 400..499 || failure.status == 401 || failure.status == 403 || failure.status == 429) return null
    return failure.message?.trim()?.takeIf { it.isNotEmpty() }
}

/**
 * Email sign-in in a sheet, one question per step: the address, then the code we emailed, or a
 * password. A code or password is never kept in saved state, so it does not survive a restart.
 */
@Composable internal fun SignInEmailSheet(api: WorkspaceApi, onClose: () -> Unit, onSignedIn: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val focus = LocalFocusManager.current
    val firstField = remember { FocusRequester() }
    var step by rememberSaveable { mutableStateOf(EmailStep.Address) }
    var email by rememberSaveable { mutableStateOf("") }
    var secret by remember { mutableStateOf("") }
    var reveal by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var resendAt by remember { mutableLongStateOf(0L) }
    var secondsLeft by remember { mutableIntStateOf(0) }

    LaunchedEffect(resendAt) {
        while (true) {
            secondsLeft = resendSecondsLeft(resendAt, System.currentTimeMillis())
            if (secondsLeft == 0) break
            delay(1_000)
        }
    }
    LaunchedEffect(step) { runCatching { firstField.requestFocus() } }

    fun fail(e: Exception) {
        error = serverReason(e) ?: context.getString(failure(e))
    }

    fun sendCode() {
        val address = email.trim()
        if (busy || !isPlausibleEmail(address)) return
        busy = true; error = null
        scope.launch {
            try {
                api.requestCode(address)
                secret = ""
                resendAt = System.currentTimeMillis() + 60_000
                step = EmailStep.Code
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) { fail(e) }
            finally { busy = false }
        }
    }

    fun submit() {
        val address = email.trim()
        val value = if (step == EmailStep.Password) secret else secret.trim()
        val ready = isPlausibleEmail(address) && (if (step == EmailStep.Password) value.isNotEmpty() else codeLooksComplete(value))
        if (busy || !ready) return
        busy = true; error = null
        focus.clearFocus()
        scope.launch {
            try {
                if (step == EmailStep.Password) api.loginPassword(address, value) else api.loginCode(address, value)
                // Success: the screen leaves composition, so `busy` stays set until then.
                secret = ""
                onSignedIn()
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) { busy = false; fail(e) }
        }
    }

    Sheet(null, close = onClose, dismissible = !busy) {
        Column(Modifier.fillMaxWidth().padding(horizontal = Space.xl).padding(bottom = Space.xl),
            verticalArrangement = Arrangement.spacedBy(Space.m)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(stringResource(R.string.signin_sheet_title), Modifier.weight(1f).semantics { heading() },
                    style = MaterialTheme.typography.titleLarge)
                IconAction(Icons.Rounded.Close, stringResource(R.string.signin_close), enabled = !busy, onClick = onClose)
            }
            error?.let { Banner(it, Tone.Danger) }
            when (step) {
                EmailStep.Address -> {
                    Caption(stringResource(R.string.signin_email_caption))
                    AuthField(email, { email = it; error = null }, stringResource(R.string.signin_email_label),
                        keyboard = KeyboardOptions(keyboardType = KeyboardType.Email, imeAction = ImeAction.Go), modifier = Modifier.focusRequester(firstField),
                        onDone = { sendCode() })
                    PrimaryButton(stringResource(R.string.signin_continue), enabled = isPlausibleEmail(email) && !busy, busy = busy) { sendCode() }
                    TextButton(onClick = { secret = ""; error = null; step = EmailStep.Password }, enabled = !busy,
                        modifier = Modifier.align(Alignment.CenterHorizontally)) {
                        Text(stringResource(R.string.signin_use_password), style = MaterialTheme.typography.labelLarge)
                    }
                }
                EmailStep.Code -> {
                    Caption(stringResource(R.string.signin_code_caption, email.trim()))
                    AuthField(secret, { secret = it; error = null }, stringResource(R.string.signin_code_label),
                        keyboard = KeyboardOptions(keyboardType = KeyboardType.NumberPassword, imeAction = ImeAction.Go), modifier = Modifier.focusRequester(firstField),
                        onDone = { submit() })
                    PrimaryButton(stringResource(R.string.signin_sign_in), enabled = codeLooksComplete(secret) && !busy, busy = busy) { submit() }
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
                        TextButton(onClick = { secret = ""; error = null; step = EmailStep.Address }, enabled = !busy) {
                            Text(stringResource(R.string.signin_change_email), style = MaterialTheme.typography.labelLarge)
                        }
                        if (secondsLeft > 0) {
                            Text(stringResource(R.string.signin_resend_in, secondsLeft), style = MaterialTheme.typography.labelLarge,
                                color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(horizontal = Space.l))
                        } else {
                            TextButton(onClick = { sendCode() }, enabled = !busy) {
                                Text(stringResource(R.string.signin_resend), style = MaterialTheme.typography.labelLarge)
                            }
                        }
                    }
                    TextButton(onClick = { secret = ""; error = null; step = EmailStep.Password }, enabled = !busy,
                        modifier = Modifier.align(Alignment.CenterHorizontally)) {
                        Text(stringResource(R.string.signin_use_password), style = MaterialTheme.typography.labelLarge)
                    }
                }
                EmailStep.Password -> {
                    val fillEmail = email.isBlank()
                    AuthField(email, { email = it; error = null }, stringResource(R.string.signin_email_label),
                        keyboard = KeyboardOptions(keyboardType = KeyboardType.Email, imeAction = ImeAction.Next), modifier = if (fillEmail) Modifier.focusRequester(firstField) else Modifier,
                        onDone = { focus.moveFocus(FocusDirection.Down) })
                    AuthField(secret, { secret = it; error = null }, stringResource(R.string.signin_password_label),
                        keyboard = KeyboardOptions(keyboardType = KeyboardType.Password, imeAction = ImeAction.Go), modifier = if (fillEmail) Modifier else Modifier.focusRequester(firstField),
                        visual = if (reveal) VisualTransformation.None else PasswordVisualTransformation(),
                        trailing = {
                            IconAction(if (reveal) Icons.Rounded.VisibilityOff else Icons.Rounded.Visibility,
                                stringResource(if (reveal) R.string.signin_hide_password else R.string.signin_show_password),
                                enabled = !busy, onClick = { reveal = !reveal })
                        },
                        onDone = { submit() })
                    PrimaryButton(stringResource(R.string.signin_sign_in),
                        enabled = isPlausibleEmail(email) && secret.isNotEmpty() && !busy, busy = busy) { submit() }
                    TextButton(onClick = { secret = ""; error = null; step = EmailStep.Address }, enabled = !busy,
                        modifier = Modifier.align(Alignment.CenterHorizontally)) {
                        Text(stringResource(R.string.signin_use_code), style = MaterialTheme.typography.labelLarge)
                    }
                }
            }
        }
    }
}

@Composable private fun Caption(text: String) =
    Text(text, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)

/** A filled field with its name above it, as the rest of the app. */
@Composable private fun AuthField(
    value: String, onChange: (String) -> Unit, label: String, keyboard: KeyboardOptions,
    modifier: Modifier = Modifier, visual: VisualTransformation = VisualTransformation.None,
    trailing: (@Composable () -> Unit)? = null, onDone: () -> Unit,
) {
    val c = MaterialTheme.colorScheme
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(label, Modifier.padding(horizontal = Space.xs), style = MaterialTheme.typography.titleSmall, color = c.onSurfaceVariant)
        BasicTextField(
            value, onChange,
            modifier.fillMaxWidth().semantics { contentDescription = label },
            enabled = true, singleLine = true, textStyle = MaterialTheme.typography.bodyLarge.copy(color = c.onSurface),
            keyboardOptions = keyboard, keyboardActions = KeyboardActions(onAny = { onDone() }),
            visualTransformation = visual, cursorBrush = SolidColor(c.primary),
            decorationBox = { inner ->
                Row(Modifier.fillMaxWidth().clip(MaterialTheme.shapes.small).background(c.surfaceContainer)
                    .heightIn(min = 52.dp).padding(start = Space.l, end = if (trailing != null) Space.xs else Space.l),
                    verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.weight(1f)) { inner() }
                    trailing?.invoke()
                }
            },
        )
    }
}
