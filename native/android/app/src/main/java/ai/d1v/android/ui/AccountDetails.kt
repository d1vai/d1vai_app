package ai.d1v.android.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import ai.d1v.android.R
import ai.d1v.android.data.AccountProfileApi
import ai.d1v.android.data.EditableProfile
import kotlinx.coroutines.launch

@Composable internal fun AccountDetails(api: AccountProfileApi) {
    var revision by remember { mutableIntStateOf(0) }
    var original by remember { mutableStateOf<EditableProfile?>(null) }
    val profile = load(api, revision) { api.profile() }
    Content(profile, { revision++ }) { item ->
        listOf(
            R.string.ui_company to item.companyName,
            R.string.ui_website to item.companyWebsite,
            R.string.ui_industry to item.industry
        ).filter { it.second.isNotBlank() }.forEach { (label,value) ->
            Text(stringResource(label), style=MaterialTheme.typography.labelLarge)
            Text(value)
        }
        OutlinedButton(onClick={original=item}) { Text(stringResource(R.string.ui_edit_profile)) }
    }
    original?.let { saved ->
        var draft by remember(saved) { mutableStateOf(saved) }
        var busy by remember { mutableStateOf(false) }
        var error by remember { mutableIntStateOf(0) }
        val scope=rememberCoroutineScope()
        AlertDialog(onDismissRequest={if(!busy) original=null}, title={Text(stringResource(R.string.ui_edit_profile))},
            text={Column(Modifier.verticalScroll(rememberScrollState()),verticalArrangement=Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(draft.companyName,{ draft=draft.copy(companyName=it) },enabled=!busy,singleLine=true,label={Text(stringResource(R.string.ui_company))})
                OutlinedTextField(draft.companyWebsite,{ draft=draft.copy(companyWebsite=it) },enabled=!busy,singleLine=true,label={Text(stringResource(R.string.ui_website))})
                OutlinedTextField(draft.industry,{ draft=draft.copy(industry=it) },enabled=!busy,singleLine=true,label={Text(stringResource(R.string.ui_industry))})
                if(error!=0) ErrorPanel(error)
            }},confirmButton={TextButton(enabled=!busy && draft!=saved,onClick={
                if(!busy) {
                    busy=true;error=0
                    scope.launch {
                        try { api.updateProfile(saved,draft); original=null;revision++ }
                        catch(e:Exception) { error=failure(e) } finally { busy=false }
                    }
                }
            }) { Text(stringResource(R.string.ui_save)) }},dismissButton={
                TextButton(onClick={original=null},enabled=!busy) {Text(stringResource(R.string.ui_cancel))}
            })
    }
}

@Composable internal fun AccountUsage(api: AccountProfileApi, revision:Int, retry:()->Unit) {
    val usage=load(api,revision) { api.usage() }
    Content(usage,retry) { data ->
        if(data==null) {
            Text(stringResource(R.string.ui_no_records))
        } else {
            data.plan?.let { Text(it,style=MaterialTheme.typography.titleMedium) }
            val missing=stringResource(R.string.ui_unreported)
            val list=buildList {
                if(data.projects!=null || data.maxProjects!=null) add(R.string.ui_projects to "${data.projects?.toString() ?: missing} / ${data.maxProjects?.toString() ?: missing}")
                if(data.workspaceSeconds!=null || data.workspaceSecondsPerMonth!=null || data.workspaceUnlimited) {
                    val limit=if(data.workspaceUnlimited) stringResource(R.string.ui_unlimited) else data.workspaceSecondsPerMonth?.toString() ?: missing
                    add(R.string.ui_workspace_seconds to "${data.workspaceSeconds?.toString() ?: missing} / $limit")
                }
                data.workspaceStorageGib?.let { add(R.string.ui_storage to "$it GiB") }
                data.workspaceProfile?.let { add(R.string.ui_workspace to it) }
                if(data.periodStart!=null && data.periodEnd!=null) add(R.string.ui_period to "${data.periodStart} – ${data.periodEnd}")
            }
            list.forEach { (label,value) ->
                Column(Modifier.fillMaxWidth().padding(vertical=Space.xs),verticalArrangement=Arrangement.spacedBy(Space.xs)) {
                    Text(stringResource(label),style=MaterialTheme.typography.labelMedium,
                        color=MaterialTheme.colorScheme.onSurfaceVariant)
                    Text(value,style=MaterialTheme.typography.titleMedium)
                    // The displayed value is always the server response; absent or unlimited
                    // denominators never become a misleading zero/full progress bar.
                    val fraction=when(label) {
                        R.string.ui_projects -> finiteRatio(data.projects,data.maxProjects)
                        R.string.ui_workspace_seconds -> if(data.workspaceUnlimited) null else finiteRatio(data.workspaceSeconds,data.workspaceSecondsPerMonth)
                        else -> null
                    }
                    if(fraction!=null) LinearProgressIndicator(progress={fraction},modifier=Modifier.fillMaxWidth().height(6.dp))
                }
            }
        }
    }
}

internal fun finiteRatio(used: Long?, limit: Long?): Float? =
    if(used==null || limit==null || used<0 || limit<=0) null
    else (used.toDouble()/limit.toDouble()).coerceIn(0.0,1.0).toFloat()
