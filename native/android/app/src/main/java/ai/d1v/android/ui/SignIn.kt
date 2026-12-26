package ai.d1v.android.ui

import android.util.Patterns
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import ai.d1v.android.R
import ai.d1v.android.data.WorkspaceApi
import kotlinx.coroutines.launch

@Composable internal fun SignIn(api: WorkspaceApi, browser: (String)->Unit, callbackError: String?, onSignedIn: ()->Unit) {
    var emailMode by rememberSaveable { mutableStateOf(false) }
    var passwordMode by rememberSaveable { mutableStateOf(false) }
    var email by remember { mutableStateOf("") }
    // Never save passwords, OTPs or tokens in an activity state bundle.
    var secret by remember { mutableStateOf("") }
    var codeSent by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var error by remember(callbackError) { mutableIntStateOf(if (callbackError.isNullOrBlank()) 0 else R.string.ui_error_auth) }
    val scope = rememberCoroutineScope()
    fun request(submit: Boolean) {
        if (busy) return
        val address = email.trim()
        if (!Patterns.EMAIL_ADDRESS.matcher(address).matches()) { error=R.string.ui_email_invalid; return }
        busy=true; error=0
        scope.launch {
            try {
                if(submit) { if(passwordMode) api.loginPassword(address,secret) else api.loginCode(address,secret.trim())
                    secret=""; onSignedIn()
                } else { api.requestCode(address); codeSent=true }
            } catch(e:Exception) { error=failure(e) } finally { busy=false }
        }
    }
    BackHandler(emailMode && !busy) { emailMode=false;secret="";error=0 }
    Box(Modifier.fillMaxSize().imePadding().navigationBarsPadding(),contentAlignment=Alignment.Center) {
        Column(Modifier.widthIn(max=460.dp).fillMaxWidth().verticalScroll(rememberScrollState()).padding(24.dp),
            verticalArrangement=Arrangement.spacedBy(12.dp)) {
            BrandMark()
            Text("D1V",style=MaterialTheme.typography.headlineLarge)
            Text(stringResource(R.string.ui_welcome),style=MaterialTheme.typography.titleLarge)
            Text(stringResource(R.string.ui_intro),color=MaterialTheme.colorScheme.onSurfaceVariant)
            if(error!=0) ErrorPanel(error)
            if(!emailMode) {
                Button(onClick={error=if(runCatching{browser(api.beginBrowserLogin())}.isFailure) R.string.ui_error_browser else 0},modifier=Modifier.fillMaxWidth()) {Text(stringResource(R.string.ui_browser))}
                OutlinedButton(onClick={emailMode=true},modifier=Modifier.fillMaxWidth()){Text(stringResource(R.string.ui_email_option))}
                HorizontalDivider()
                // These are public pages (the same destinations as Windows EntryModel /
                // AccountSettingsModel), not authenticated redirects or a WebView.
                listOf(R.string.ui_help to "https://www.d1v.ai/docs",
                    R.string.ui_community to "https://www.d1v.ai/community",
                    R.string.ui_pricing to "https://www.d1v.ai/pricing").forEach { (label,url) ->
                    TextButton(onClick={error=if(runCatching { browser(url) }.isFailure) R.string.ui_error_browser else 0}) {
                        Text(stringResource(label))
                    }
                }
            } else {
                OutlinedTextField(email,{email=it;codeSent=false;secret=""},enabled=!busy,singleLine=true,label={Text(stringResource(R.string.ui_email))},
                    keyboardOptions=KeyboardOptions(keyboardType=KeyboardType.Email),modifier=Modifier.fillMaxWidth())
                if(!passwordMode && !codeSent) {
                    Button(onClick={request(false)},enabled=!busy&&email.isNotBlank()){Text(stringResource(R.string.ui_send_code))}
                } else {
                    if(!passwordMode) Text(stringResource(R.string.ui_code_sent))
                    OutlinedTextField(secret,{secret=it},enabled=!busy,singleLine=true,modifier=Modifier.fillMaxWidth(),
                        visualTransformation=if(passwordMode) PasswordVisualTransformation() else VisualTransformation.None,
                        keyboardOptions=KeyboardOptions(keyboardType=if(passwordMode) KeyboardType.Password else KeyboardType.NumberPassword),
                        label={Text(stringResource(if(passwordMode) R.string.ui_password else R.string.ui_code))})
                    Button(onClick={request(true)},enabled=!busy&&secret.isNotBlank()){Text(stringResource(R.string.ui_sign_in))}
                    if(!passwordMode) TextButton(onClick={request(false)},enabled=!busy){Text(stringResource(R.string.ui_resend))}
                }
                TextButton(onClick={passwordMode=!passwordMode;secret="";error=0},enabled=!busy) {
                    Text(stringResource(if(passwordMode) R.string.ui_use_code else R.string.ui_use_password))
                }
                TextButton(onClick={emailMode=false;secret="";error=0},enabled=!busy){Text(stringResource(R.string.ui_back))}
                if(busy) Progress()
            }
        }
    }
}
