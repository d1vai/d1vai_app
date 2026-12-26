package ai.d1v.android.ui

import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import ai.d1v.android.R
import ai.d1v.android.data.*
import kotlinx.coroutines.launch

@Composable internal fun Projects(api: WorkspaceApi, org:String?, selectOrg:(String?)->Unit, open: (Project)->Unit) {
    var revision by remember { mutableIntStateOf(0) }
    var query by rememberSaveable { mutableStateOf("") }
    var create by remember { mutableStateOf(false) }
    val projects = load(api,org,revision) { api.projects(org) }
    Column(Modifier.fillMaxSize().padding(horizontal=16.dp),verticalArrangement=Arrangement.spacedBy(8.dp)) {
        Row(Modifier.fillMaxWidth(),horizontalArrangement=Arrangement.SpaceBetween,verticalAlignment=Alignment.CenterVertically){
            Text(stringResource(R.string.ui_projects),style=MaterialTheme.typography.headlineMedium)
            TextButton(onClick={revision++}){Text(stringResource(R.string.ui_refresh))}
        }
        OrgPicker(api,org,selectOrg)
        OutlinedTextField(query,{query=it},label={Text(stringResource(R.string.ui_search))},singleLine=true,modifier=Modifier.fillMaxWidth())
        Button(onClick={create=true}){Text(stringResource(R.string.ui_new_project))}
        Content(projects,{revision++}) { list ->
            val shown=list.filter { p -> p.status.lowercase()!="archived" &&
                (p.name.contains(query,ignoreCase=true) || p.summary.contains(query,ignoreCase=true)) }
            if(shown.isEmpty()) {
                Text(stringResource(if (query.isBlank()) R.string.ui_empty else R.string.ui_no_match), style=MaterialTheme.typography.titleMedium)
                Text(stringResource(if (query.isBlank()) R.string.ui_new_hint else R.string.ui_no_match_detail))
            } else LazyColumn(Modifier.fillMaxSize()) {
                items(shown.distinctBy { it.id },key={it.id}) { p ->
                    ListItem(modifier=Modifier.fillMaxWidth().clickable { open(p) },
                        headlineContent={Text(p.name.ifBlank { p.id },maxLines=2,overflow=TextOverflow.Ellipsis)},
                        supportingContent={if(p.summary.isNotBlank()) Text(p.summary,maxLines=2,overflow=TextOverflow.Ellipsis)},
                        overlineContent={if(p.status.isNotBlank()) Text(p.status)})
                    HorizontalDivider()
                }
            }
        }
    }
    if(create) NewProject(api,org,close={create=false},created={p->create=false;revision++;open(p)})
}

@Composable private fun NewProject(api: WorkspaceApi, org:String?, close:()->Unit,created:(Project)->Unit) {
    var name by remember { mutableStateOf("") }
    var description by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableIntStateOf(0) }
    val scope=rememberCoroutineScope()
    AlertDialog(onDismissRequest={if(!busy) close()},title={Text(stringResource(R.string.ui_new_project))},
        text={Column(Modifier.verticalScroll(rememberScrollState()),verticalArrangement=Arrangement.spacedBy(8.dp)){
            Text(stringResource(R.string.ui_new_hint))
            OutlinedTextField(name,{name=it},singleLine=true,enabled=!busy,label={Text(stringResource(R.string.ui_name))})
            OutlinedTextField(description,{description=it},minLines=3,maxLines=6,enabled=!busy,label={Text(stringResource(R.string.ui_description))})
            if(busy) Progress(R.string.ui_create_progress)
            if(error!=0) ErrorPanel(error)
        }}, dismissButton={TextButton(onClick=close,enabled=!busy){ Text(stringResource(R.string.ui_cancel)) }},
        confirmButton={Button(enabled=!busy && description.trim().length>=3,onClick={
            if(!busy) {
                busy=true; error=0
                scope.launch {
                    try {
                        val id=api.createProject(name.trim(),description.trim(),org)
                        created(Project(id,name.trim().ifBlank { id },description.trim(),""))
                    } catch(e:Exception){ error=failure(e) } finally { busy=false }
                }
            }
        }){Text(stringResource(R.string.ui_create))}})
}

private enum class Section(val label:Int) { Overview(R.string.ui_overview), Chat(R.string.ui_chat), Files(R.string.ui_files), Terminal(R.string.ui_terminal) }

@Composable internal fun ProjectWorkspace(api:WorkspaceApi,p:Project,browser:(String)->Unit,terminal:@Composable ()->Unit,back:()->Unit) {
    var section by rememberSaveable(p.id) { mutableStateOf(Section.Overview) }
    var inspector by rememberSaveable(p.id) { mutableStateOf<InspectorSection?>(null) }
    var selectedPath by rememberSaveable(p.id) { mutableStateOf<String?>(null) }
    val navigateBack: () -> Unit = {
        when {
            section==Section.Overview && inspector!=null -> inspector=null
            section==Section.Files && selectedPath!=null -> selectedPath=null
            section!=Section.Overview -> section=Section.Overview
            else -> back()
        }
    }
    BackHandler { navigateBack() }
    Column(Modifier.fillMaxSize().imePadding().navigationBarsPadding()) {
        Row(Modifier.fillMaxWidth().padding(end=12.dp),verticalAlignment=Alignment.CenterVertically) {
            TextButton(onClick=navigateBack){Text(stringResource(R.string.ui_back))}
            Text(p.name.ifBlank { p.id }, style=MaterialTheme.typography.titleLarge,maxLines=1,overflow=TextOverflow.Ellipsis)
        }
        TabRow(selectedTabIndex=section.ordinal) { Section.entries.forEach { dest ->
            Tab(selected=section==dest,onClick={section=dest},text={Text(stringResource(dest.label))})
        } }
        when(section) {
            Section.Overview -> if (inspector!=null && api is ProjectInspectorApi) {
                Inspector(api,p.id,checkNotNull(inspector))
            } else {
                var error by remember { mutableStateOf(false) }
                Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),verticalArrangement=Arrangement.spacedBy(12.dp)) {
                    Text(stringResource(R.string.ui_project),style=MaterialTheme.typography.labelLarge,color=MaterialTheme.colorScheme.primary)
                    Text(p.name.ifBlank { p.id },style=MaterialTheme.typography.headlineMedium)
                    if(p.summary.isNotBlank()) Text(p.summary)
                    Text(p.status.ifBlank { stringResource(R.string.ui_unknown_status) },style=MaterialTheme.typography.bodySmall)
                    Button(onClick={section=Section.Chat}){Text(stringResource(R.string.ui_start_chat))}
                    OutlinedButton(onClick={section=Section.Files}){Text(stringResource(R.string.ui_files))}
                    HorizontalDivider()
                    Text(stringResource(R.string.ui_project_tools),style=MaterialTheme.typography.titleMedium)
                    if(api is ProjectInspectorApi) InspectorSection.entries.forEach { item ->
                        OutlinedButton(onClick={inspector=item},modifier=Modifier.fillMaxWidth()) {
                            Text(stringResource(item.label()))
                        }
                    }
                    Text(stringResource(R.string.ui_tools_info))
                    if(error) ErrorPanel(R.string.ui_error_browser)
                    // Same official destination as ProjectWebLink in Apple's DeploymentModels.
                    TextButton(onClick={error=runCatching { browser("https://www.d1v.ai/project/${Uri.encode(p.id)}") }.isFailure}) {
                        Text(stringResource(R.string.ui_web))
                    }
                }
            }
            Section.Terminal -> terminal()
            Section.Chat -> ChatScreen(api,p.id)
            Section.Files -> FileBrowser(api,p.id,selectedPath,{selectedPath=it})
        }
    }
}

@Composable private fun FileBrowser(api:WorkspaceApi,id:String,path:String?,pick:(String?)->Unit) {
    var reload by remember { mutableIntStateOf(0) }
    if(path!=null) {
        val content=load(api,id,path,reload){api.file(id,path)}
        Column(Modifier.fillMaxSize().padding(16.dp)) {
            Text(path,style=MaterialTheme.typography.titleMedium)
            Content(content,{reload++}) { body ->
                SelectionContainer { Text(body,Modifier.verticalScroll(rememberScrollState()).horizontalScroll(rememberScrollState()),fontFamily=FontFamily.Monospace) }
            }
        }
    } else {
        val files=load(api,id,reload){api.files(id)}
        Content(files,{reload++}) { paths ->
            if(paths.isEmpty()) Text(stringResource(R.string.ui_empty_files),Modifier.padding(16.dp))
            else LazyColumn {
                items(paths.distinct(),key={it}) { name ->
                    ListItem(modifier=Modifier.clickable { pick(name) },headlineContent={Text(name,fontFamily=FontFamily.Monospace,maxLines=2)})
                }
            }
        }
    }
}


private fun InspectorSection.label():Int = when(this) {
    InspectorSection.DEPLOYMENTS -> R.string.ui_deployments
    InspectorSection.DOMAINS -> R.string.ui_domains
    InspectorSection.COMMITS -> R.string.ui_commits
    InspectorSection.SCHEMA -> R.string.ui_schema
    InspectorSection.STORAGE -> R.string.ui_storage
    InspectorSection.ANALYTICS -> R.string.ui_analytics
    InspectorSection.PAYMENTS -> R.string.ui_payments
}

@Composable private fun Inspector(api:ProjectInspectorApi,id:String,section:InspectorSection) {
    var revision by remember { mutableIntStateOf(0) }
    val rows=load(api,id,section,revision){api.inspect(id,section)}
    Column(Modifier.fillMaxSize().padding(12.dp)) {
        Row(Modifier.fillMaxWidth(),verticalAlignment=Alignment.CenterVertically,horizontalArrangement=Arrangement.SpaceBetween) {
            Text(stringResource(section.label()),style=MaterialTheme.typography.titleLarge)
            TextButton(onClick={revision++}) { Text(stringResource(R.string.ui_refresh)) }
        }
        Content(rows,{revision++}) { list ->
            if(list.isEmpty()) Text(stringResource(R.string.ui_no_records))
            else LazyColumn { items(list) { r ->
                ListItem(headlineContent={Text(r.title)},supportingContent={if(r.subtitle.isNotBlank()) Text(r.subtitle)})
                HorizontalDivider()
            } }
        }
    }
}


@Composable internal fun OrgPicker(api:WorkspaceApi,org:String?,pick:(String?)->Unit) {
    var showOrgs by remember { mutableStateOf(false) }
    var revision by remember { mutableIntStateOf(0) }
    val orgs = load(api,revision) { api.organizations() }
        Box {
            OutlinedButton(onClick={showOrgs=true}) {
                val selectedOrg = (orgs as? Resource.Ready<List<Organization>>)?.value?.firstOrNull { it.id==org }?.name
                Text(selectedOrg ?: stringResource(R.string.ui_personal))
            }
            DropdownMenu(expanded=showOrgs,onDismissRequest={showOrgs=false}){
                DropdownMenuItem(text={Text(stringResource(R.string.ui_personal))},onClick={pick(null);showOrgs=false})
                Content(orgs,{revision++}) { list -> list.forEach { item ->
                    DropdownMenuItem(text={Text(item.name)},onClick={pick(item.id);showOrgs=false})
                } }
            }
        }
}
