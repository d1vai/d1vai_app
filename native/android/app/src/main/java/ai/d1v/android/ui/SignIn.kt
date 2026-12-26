package ai.d1v.android.ui

import android.util.Patterns
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import ai.d1v.android.R
import ai.d1v.android.data.WorkspaceApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.CancellationException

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
    val focus = LocalFocusManager.current
    fun request(submit: Boolean) {
        if (busy) return
        val address = email.trim()
        if (!Patterns.EMAIL_ADDRESS.matcher(address).matches()) { error=R.string.ui_email_invalid; return }
        busy=true; error=0
        focus.clearFocus()
        scope.launch {
            try {
                if(submit) { if(passwordMode) api.loginPassword(address,secret) else api.loginCode(address,secret.trim())
                    secret=""; onSignedIn()
                } else { api.requestCode(address); codeSent=true }
            } catch(e:CancellationException){throw e} catch(e:Exception) { error=failure(e) } finally { busy=false }
        }
    }
    BackHandler(emailMode && !busy) { emailMode=false;secret="";error=0 }
    Box(Modifier.fillMaxSize().navigationBarsPadding(),contentAlignment=Alignment.Center) {
        Column(Modifier.widthIn(max=460.dp).fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal=Space.xl,vertical=Space.xxl),
            verticalArrangement=Arrangement.spacedBy(Space.l)) {
            Column(verticalArrangement=Arrangement.spacedBy(Space.m)) {
                BrandMark(72.dp)
                Text("D1V",style=MaterialTheme.typography.titleLarge)
                Text(stringResource(R.string.ui_welcome),style=MaterialTheme.typography.headlineLarge,
                    modifier=Modifier.semantics { heading() })
                Text(stringResource(R.string.ui_intro),style=MaterialTheme.typography.bodyLarge,color=MaterialTheme.colorScheme.onSurfaceVariant)
            }
            GroupSurface {
                Column(Modifier.padding(Space.l),verticalArrangement=Arrangement.spacedBy(Space.m)) {
                    if(error!=0) ErrorPanel(error)
                    if(!emailMode) {
                        Button(onClick={error=if(runCatching{browser(api.beginBrowserLogin())}.isFailure) R.string.ui_error_browser else 0},
                            modifier=Modifier.fillMaxWidth().heightIn(min=52.dp),shape=MaterialTheme.shapes.small) {
                            Text(stringResource(R.string.ui_browser))
                        }
                        Text(stringResource(R.string.ui_external),style=MaterialTheme.typography.bodySmall,
                            color=MaterialTheme.colorScheme.onSurfaceVariant,modifier=Modifier.align(Alignment.CenterHorizontally))
                        OutlinedButton(onClick={emailMode=true},modifier=Modifier.fillMaxWidth().heightIn(min=48.dp),
                            shape=MaterialTheme.shapes.small){Text(stringResource(R.string.ui_email_option))}
                    } else {
                        SectionLabel(R.string.ui_email_option)
                        OutlinedTextField(email,{email=it;codeSent=false;secret="";error=0},enabled=!busy,singleLine=true,label={Text(stringResource(R.string.ui_email))},
                            keyboardOptions=KeyboardOptions(keyboardType=KeyboardType.Email,imeAction=if(passwordMode||codeSent) ImeAction.Next else ImeAction.Go),
                            keyboardActions=KeyboardActions(onGo={if(!passwordMode&&!codeSent) request(false)}),modifier=Modifier.fillMaxWidth())
                        if(!passwordMode && !codeSent) {
                            Button(onClick={request(false)},enabled=!busy&&email.isNotBlank(),
                                modifier=Modifier.fillMaxWidth().heightIn(min=48.dp),shape=MaterialTheme.shapes.small){Text(stringResource(R.string.ui_send_code))}
                        } else {
                            if(!passwordMode) Text(stringResource(R.string.ui_code_sent),style=MaterialTheme.typography.bodySmall)
                            OutlinedTextField(secret,{secret=it},enabled=!busy,singleLine=true,modifier=Modifier.fillMaxWidth(),
                                visualTransformation=if(passwordMode) PasswordVisualTransformation() else VisualTransformation.None,
                                keyboardOptions=KeyboardOptions(keyboardType=if(passwordMode) KeyboardType.Password else KeyboardType.NumberPassword,imeAction=ImeAction.Go),
                                keyboardActions=KeyboardActions(onGo={if(secret.isNotBlank()) request(true)}),
                                label={Text(stringResource(if(passwordMode) R.string.ui_password else R.string.ui_code))})
                            Button(onClick={request(true)},enabled=!busy&&secret.isNotBlank(),
                                modifier=Modifier.fillMaxWidth().heightIn(min=48.dp),shape=MaterialTheme.shapes.small){Text(stringResource(R.string.ui_sign_in))}
                            if(!passwordMode) TextButton(onClick={request(false)},enabled=!busy){Text(stringResource(R.string.ui_resend))}
                        }
                        TextButton(onClick={passwordMode=!passwordMode;secret="";error=0},enabled=!busy,modifier=Modifier.fillMaxWidth()) {
                            Text(stringResource(if(passwordMode) R.string.ui_use_code else R.string.ui_use_password))
                        }
                        TextButton(onClick={emailMode=false;secret="";error=0},enabled=!busy,modifier=Modifier.fillMaxWidth()){Text(stringResource(R.string.ui_back))}
                        if(busy) Progress()
                    }
                }
            }
            if(!emailMode) {
                GroupSurface {
                    val publicLinks = listOf(R.string.ui_help to "https://www.d1v.ai/docs", R.string.ui_community to "https://www.d1v.ai/community",
                        R.string.ui_pricing to "https://www.d1v.ai/pricing")
                    publicLinks.forEachIndexed { index,(label,url) ->
                        if(index>0) HorizontalDivider()
                        ActionRow(stringResource(label)){error=if(runCatching { browser(url) }.isFailure) R.string.ui_error_browser else 0}
                    }
                }
            }
        }
    }
}
