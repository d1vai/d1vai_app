package ai.d1v.android.ui

import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.ExperimentalFoundationApi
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
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import ai.d1v.android.R
import ai.d1v.android.data.*
import kotlinx.coroutines.launch
import kotlinx.coroutines.CancellationException

@Composable internal fun Projects(api: WorkspaceApi, org:String?, selectOrg:(String?)->Unit, open: (Project)->Unit) {
    var revision by remember { mutableIntStateOf(0) }
    var query by rememberSaveable { mutableStateOf("") }
    var create by remember { mutableStateOf(false) }
    val projects = load(api,org,revision) { api.projects(org) }
    Readable(Modifier.fillMaxSize()) {
        LazyColumn(modifier=Modifier.fillMaxSize(),contentPadding=PaddingValues(Space.l),
            verticalArrangement=Arrangement.spacedBy(Space.m)) {
            item(key="projects-header") {
                Column(verticalArrangement=Arrangement.spacedBy(Space.m)) {
                    Row(Modifier.fillMaxWidth(),verticalAlignment=Alignment.CenterVertically) {
                        Text(stringResource(R.string.ui_projects),Modifier.weight(1f).semantics { heading() },
                            style=MaterialTheme.typography.headlineMedium)
                        TextButton(onClick={revision++}){Text(stringResource(R.string.ui_refresh))}
                    }
                    OrgPicker(api,org,selectOrg)
                    OutlinedTextField(query,{query=it},label={Text(stringResource(R.string.ui_search))},
                        singleLine=true,modifier=Modifier.fillMaxWidth(),shape=MaterialTheme.shapes.small)
                    Button(onClick={create=true},modifier=Modifier.fillMaxWidth().heightIn(min=48.dp),
                        shape=MaterialTheme.shapes.small) {Text(stringResource(R.string.ui_new_project))}
                }
            }
            when (val data=projects) {
                Resource.Loading -> item { Progress() }
                is Resource.Failed -> item { ErrorPanel(data.message,{revision++}) }
                is Resource.Ready -> {
                    val shown=data.value.filter { p -> !p.status.equals("archived",ignoreCase=true) &&
                        (p.name.contains(query,ignoreCase=true) || p.summary.contains(query,ignoreCase=true)) }.distinctBy { it.id }
                    if(shown.isEmpty()) item(key="empty") {
                        EmptyPanel(if(query.isBlank()) R.string.ui_empty else R.string.ui_no_match,
                            if(query.isBlank()) R.string.ui_new_hint else R.string.ui_no_match_detail)
                    } else items(shown,key={it.id},contentType={"project"}) { p ->
                        ProjectCard(p) { open(p) }
                    }
                }
            }
        }
    }
    if(create) NewProject(api,org,close={create=false},created={p->create=false;revision++;open(p)})
}

@Composable private fun ProjectCard(p: Project, action: () -> Unit) {
    val name=p.name.ifBlank { p.id }
    Surface(shape=MaterialTheme.shapes.medium,color=MaterialTheme.colorScheme.surfaceContainerLowest,
        border=BorderStroke(1.dp,MaterialTheme.colorScheme.outlineVariant),
        modifier=Modifier.fillMaxWidth().clickable(role=Role.Button,onClick=action)) {
        Row(Modifier.fillMaxWidth().padding(Space.l),verticalAlignment=Alignment.CenterVertically,
            horizontalArrangement=Arrangement.spacedBy(Space.m)) {
            Surface(Modifier.size(44.dp),shape=MaterialTheme.shapes.small,color=MaterialTheme.colorScheme.primaryContainer,contentColor=MaterialTheme.colorScheme.onPrimaryContainer) {
                Box(contentAlignment=Alignment.Center) { Mark(Destination.Projects) }
            }
            Column(Modifier.weight(1f),verticalArrangement=Arrangement.spacedBy(Space.xs)) {
                Text(name,style=MaterialTheme.typography.titleMedium,maxLines=3,overflow=TextOverflow.Ellipsis)
                if(p.summary.isNotBlank()) Text(p.summary,style=MaterialTheme.typography.bodySmall,
                    color=MaterialTheme.colorScheme.onSurfaceVariant,maxLines=2,overflow=TextOverflow.Ellipsis)
                if(p.status.isNotBlank()) StatusPill(p.status)
            }
            Chevron()
        }
    }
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
                    } catch(e:CancellationException){throw e} catch(e:Exception){ error=failure(e) } finally { busy=false }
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
    BoxWithConstraints(Modifier.fillMaxSize().navigationBarsPadding()) {
        val compactEditor = section==Section.Chat && maxHeight < 330.dp && WindowInsets.ime.getBottom(LocalDensity.current)>0
        Column(Modifier.fillMaxSize()) {
            Surface(color=MaterialTheme.colorScheme.surfaceContainerLow) {
                Row(Modifier.fillMaxWidth().padding(end=Space.l),verticalAlignment=Alignment.CenterVertically) {
                    TextButton(onClick=navigateBack){Text(stringResource(R.string.ui_back))}
                    Text(p.name.ifBlank { p.id },Modifier.weight(1f).semantics { heading() },
                        style=MaterialTheme.typography.titleMedium,maxLines=2,overflow=TextOverflow.Ellipsis)
                }
            }
            if(!compactEditor) ScrollableTabRow(selectedTabIndex=section.ordinal,edgePadding=Space.s,
                containerColor=MaterialTheme.colorScheme.surfaceContainerLow) {
                Section.entries.forEach { dest ->
                    Tab(selected=section==dest,onClick={section=dest},
                        selectedContentColor=MaterialTheme.colorScheme.primary,
                        unselectedContentColor=MaterialTheme.colorScheme.onSurfaceVariant,
                        text={Text(stringResource(dest.label),style=MaterialTheme.typography.labelLarge)})
                }
            } else HorizontalDivider()
            Box(Modifier.weight(1f).fillMaxWidth()) {
                when(section) {
                    Section.Overview -> if (inspector!=null && api is ProjectInspectorApi) {
                        Inspector(api,p.id,checkNotNull(inspector))
                    } else {
                        var error by remember { mutableStateOf(false) }
                        Readable(Modifier.fillMaxSize()) {
                            Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(Space.l),
                                verticalArrangement=Arrangement.spacedBy(Space.l)) {
                                GroupSurface {
                                    Column(Modifier.padding(Space.l),verticalArrangement=Arrangement.spacedBy(Space.m)) {
                                        Text(stringResource(R.string.ui_project),style=MaterialTheme.typography.labelMedium,
                                            color=MaterialTheme.colorScheme.onSurfaceVariant)
                                        Text(p.name.ifBlank { p.id },style=MaterialTheme.typography.headlineSmall)
                                        if(p.summary.isNotBlank()) Text(p.summary,style=MaterialTheme.typography.bodyMedium)
                                        StatusPill(p.status.ifBlank { stringResource(R.string.ui_unknown_status) })
                                        Button(onClick={section=Section.Chat},modifier=Modifier.fillMaxWidth().heightIn(min=48.dp),
                                            shape=MaterialTheme.shapes.small){Text(stringResource(R.string.ui_start_chat))}
                                        OutlinedButton(onClick={section=Section.Files},modifier=Modifier.fillMaxWidth().heightIn(min=48.dp),
                                            shape=MaterialTheme.shapes.small){Text(stringResource(R.string.ui_files))}
                                    }
                                }
                                SectionLabel(R.string.ui_project_tools)
                                if(api is ProjectInspectorApi) GroupSurface {
                                    InspectorSection.entries.forEachIndexed { index,item ->
                                        if(index>0) HorizontalDivider()
                                        ActionRow(stringResource(item.label())){inspector=item}
                                    }
                                }
                                Text(stringResource(R.string.ui_tools_info),style=MaterialTheme.typography.bodySmall,
                                    color=MaterialTheme.colorScheme.onSurfaceVariant)
                                if(error) ErrorPanel(R.string.ui_error_browser)
                                OutlinedButton(onClick={error=runCatching { browser("https://www.d1v.ai/project/${Uri.encode(p.id)}") }.isFailure},
                                    modifier=Modifier.fillMaxWidth().heightIn(min=48.dp),shape=MaterialTheme.shapes.small) {
                                    Column(horizontalAlignment=Alignment.CenterHorizontally) {
                                        Text(stringResource(R.string.ui_web))
                                        Text(stringResource(R.string.ui_external),style=MaterialTheme.typography.bodySmall)
                                    }
                                }
                            }
                        }
                    }
                    Section.Terminal -> terminal()
                    Section.Chat -> ChatScreen(api,p.id)
                    Section.Files -> FileBrowser(api,p.id,selectedPath,{selectedPath=it})
                }
            }
        }
    }
}

@Composable private fun FileBrowser(api:WorkspaceApi,id:String,path:String?,pick:(String?)->Unit) {
    var reload by remember { mutableIntStateOf(0) }
    if(path!=null) {
        val content=load(api,id,path,reload){api.file(id,path)}
        Column(Modifier.fillMaxSize().padding(Space.l),verticalArrangement=Arrangement.spacedBy(Space.m)) {
            Text(path,style=MaterialTheme.typography.titleMedium,modifier=Modifier.semantics { heading() })
            Content(content,{reload++}) { body ->
                Surface(shape=MaterialTheme.shapes.medium,color=MaterialTheme.colorScheme.surfaceContainer,
                    border=BorderStroke(1.dp,MaterialTheme.colorScheme.outlineVariant)) {
                    SelectionContainer { Text(body,Modifier.verticalScroll(rememberScrollState()).horizontalScroll(rememberScrollState()).padding(Space.m),
                        fontFamily=FontFamily.Monospace,style=MaterialTheme.typography.bodySmall) }
                }
            }
        }
    } else {
        val files=load(api,id,reload){api.files(id)}
        Content(files,{reload++}) { paths ->
            if(paths.isEmpty()) Text(stringResource(R.string.ui_empty_files),Modifier.padding(16.dp))
            else Readable(Modifier.fillMaxSize()) {
                LazyColumn(contentPadding=PaddingValues(Space.l)) {
                    items(paths.distinct(),key={it}) { name ->
                        ActionRow(name) {pick(name)}
                        HorizontalDivider()
                    }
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
            OutlinedButton(onClick={showOrgs=true},modifier=Modifier.heightIn(min=48.dp),shape=MaterialTheme.shapes.small) {
                val selectedOrg = (orgs as? Resource.Ready<List<Organization>>)?.value?.firstOrNull { it.id==org }?.name
                Text(selectedOrg ?: if(org==null) stringResource(R.string.ui_personal) else stringResource(R.string.ui_organization),Modifier.weight(1f,fill=false))
                Spacer(Modifier.width(Space.s));Chevron()
            }
            DropdownMenu(expanded=showOrgs,onDismissRequest={showOrgs=false}){
                DropdownMenuItem(text={Text(stringResource(R.string.ui_personal))},onClick={pick(null);showOrgs=false})
                Content(orgs,{revision++}) { list -> list.forEach { item ->
                    DropdownMenuItem(text={Text(item.name)},onClick={pick(item.id);showOrgs=false})
                } }
            }
        }
}
