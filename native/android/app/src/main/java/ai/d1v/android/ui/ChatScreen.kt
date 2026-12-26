package ai.d1v.android.ui

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import ai.d1v.android.R
import ai.d1v.android.data.*
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

@Composable internal fun ChatScreen(api:WorkspaceApi,project:String) {
    val scope=rememberCoroutineScope()
    val controller=remember(api,project) { ChatController(api,project,scope) }
    val owner=LocalLifecycleOwner.current
    DisposableEffect(controller,owner) {
        // On returning to the app, read server state; a fresh subscription does not submit a new turn.
        val observer=LifecycleEventObserver { _,ev -> if(ev==Lifecycle.Event.ON_START) controller.refresh() }
        owner.lifecycle.addObserver(observer)
        onDispose { owner.lifecycle.removeObserver(observer);controller.close() }
    }
    val state by controller.state.collectAsState()
    var draft by rememberSaveable(project) { mutableStateOf("") }
    var engine by rememberSaveable(project) { mutableStateOf("codex") }
    var model by rememberSaveable(project) { mutableStateOf<String?>(null) }
    var choose by remember { mutableStateOf(false) }
    val resolver=LocalContext.current.contentResolver
    var image by remember(project) { mutableStateOf<ChatImage?>(null) }
    var picking by remember { mutableStateOf(false) }
    var imageError by remember { mutableStateOf(false) }
    val picker=rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        if(uri!=null) {
            picking=true; imageError=false
            scope.launch {
                try { image=ChatImage.read(resolver,uri) }
                catch(e:CancellationException){ throw e }
                catch(_:Exception){image=null;imageError=true}
                finally {picking=false}
            }
        }
    }
    val list=rememberLazyListState()
    var followTail by remember { mutableStateOf(true) }
    LaunchedEffect(list) { snapshotFlow { list.isScrollInProgress to list.canScrollForward }.collect { (moving, more) -> if(moving) followTail=!more } }
    LaunchedEffect(state.rows.size, state.rows.lastOrNull()?.text?.length) {
        if(followTail && state.rows.isNotEmpty()) list.scrollToItem(list.layoutInfo.totalItemsCount.minus(1).coerceAtLeast(0))
    }
    Column(Modifier.fillMaxSize().testTag("chat:$project")) {
        if(state.error!=0) ErrorPanel(state.error)
        if(state.interrupted)
            Row(Modifier.fillMaxWidth().padding(horizontal=12.dp),verticalAlignment=Alignment.CenterVertically) {
                Text(stringResource(R.string.ui_disconnected),Modifier.weight(1f),style=MaterialTheme.typography.bodySmall)
                TextButton(onClick=controller::refresh, enabled=!state.loading){Text(stringResource(R.string.ui_resume))}
            }
        when(state.handoff) {
            "dropped" -> R.string.ui_handoff_dropped
            "condensed" -> R.string.ui_handoff_condensed
            "carried" -> R.string.ui_handoff_carried
            else -> null
        }?.let { Text(stringResource(it),Modifier.padding(horizontal=16.dp),style=MaterialTheme.typography.bodySmall) }
        if(state.loading) Progress()
        LazyColumn(Modifier.weight(1f).fillMaxWidth(),state=list,contentPadding=PaddingValues(12.dp),
            verticalArrangement=Arrangement.spacedBy(9.dp)) {
            if(state.hasEarlier) item(key="paging"){TextButton(onClick=controller::earlier,enabled=!state.paging){Text(stringResource(R.string.ui_earlier))}}
            if(state.rows.isEmpty() && !state.loading && !state.interrupted) item { Column(Modifier.padding(8.dp)){
                Text(stringResource(R.string.ui_empty_chat),style=MaterialTheme.typography.titleLarge)
                Text(stringResource(R.string.ui_chat_hint),color=MaterialTheme.colorScheme.onSurfaceVariant)
            } }
            items(state.rows,key={"message:"+it.id}) { row ->
                val mine=row.role=="user"
                val role=when(row.role){"user"->stringResource(R.string.ui_you);"assistant"->stringResource(R.string.ui_agent);else->row.role}
                Column(modifier=Modifier.fillMaxWidth(),horizontalAlignment=if(mine) Alignment.End else Alignment.Start) {
                    Text(role,style=MaterialTheme.typography.labelSmall,color=MaterialTheme.colorScheme.onSurfaceVariant)
                    Surface(shape=MaterialTheme.shapes.medium,color=when {
                        mine -> MaterialTheme.colorScheme.secondaryContainer
                        row.role=="error" -> MaterialTheme.colorScheme.errorContainer
                        else -> MaterialTheme.colorScheme.surfaceContainer
                    }) {
                        SelectionContainer { Text(row.text,Modifier.padding(10.dp),
                            fontFamily=if(row.role=="tool") FontFamily.Monospace else null) }
                    }
                }
            }
        }
        HorizontalDivider()
        Column(Modifier.fillMaxWidth().padding(horizontal=12.dp,vertical=6.dp),verticalArrangement=Arrangement.spacedBy(4.dp)){
            if(imageError) ErrorPanel(R.string.ui_invalid_image)
            if(image!=null) Row(verticalAlignment=Alignment.CenterVertically) {
                Text(stringResource(R.string.ui_image_ready),Modifier.weight(1f),style=MaterialTheme.typography.bodySmall)
                TextButton(onClick={image=null},enabled=!state.sending){Text(stringResource(R.string.ui_remove))}
            }
            Row(verticalAlignment=Alignment.CenterVertically) {
                if(api is ImageUploadApi) TextButton(enabled=!state.sending && !picking,onClick={picker.launch("image/*")}) {
                    Text(stringResource(R.string.ui_add_image))
                }
            TextButton(onClick={choose=true}, enabled=!state.sending) {
                Text((if(engine=="claude") "Claude Code" else "Codex") + " · " + (model ?: stringResource(R.string.ui_default_model)),
                    maxLines=1,overflow=TextOverflow.Ellipsis)
            }
            }
            Row(verticalAlignment=Alignment.Bottom,horizontalArrangement=Arrangement.spacedBy(6.dp)) {
                OutlinedTextField(draft,{draft=it}, label={Text(stringResource(R.string.ui_compose))}, maxLines=4,
                    modifier=Modifier.weight(1f).testTag("composer"),enabled=!state.sending)
                if(state.active!=null) OutlinedButton(onClick=controller::stop,enabled=!state.sending){Text(stringResource(R.string.ui_stop))}
                else Button(onClick={
                    val selectedImage=image
                    val preparation: (suspend (String)->String)? = if(selectedImage!=null && api is ImageUploadApi)
                        { text -> selectedImage.attach(text,api) } else null
                    controller.send(draft,engine,model,preparation){draft="";image=null;followTail=true}
                },enabled=(draft.isNotBlank() || image!=null)&&!picking&&!state.sending&&!state.loading&&!state.interrupted) {
                    Text(stringResource(R.string.ui_send))
                }
            }
            if(state.active!=null || state.sending) Text(stringResource(R.string.ui_received),style=MaterialTheme.typography.labelSmall)
        }
    }
    if(choose) ModelPicker(api,engine,model,{e,m->engine=e;model=m;choose=false},{choose=false})
}

@Composable private fun ModelPicker(api:WorkspaceApi,engine:String,model:String?,pick:(String,String?)->Unit,close:()->Unit) {
    var selected by remember { mutableStateOf(engine) }
    var choice by remember { mutableStateOf(model) }
    var query by remember { mutableStateOf("") }
    var revision by remember { mutableIntStateOf(0) }
    val models=load(api,revision){api.models()}
    AlertDialog(onDismissRequest=close,title={Text(stringResource(R.string.ui_model))},text={
        Column(verticalArrangement=Arrangement.spacedBy(4.dp)) {
            Text(stringResource(R.string.ui_engine),style=MaterialTheme.typography.labelLarge)
            Row(horizontalArrangement=Arrangement.spacedBy(6.dp)) { listOf("claude" to "Claude Code", "codex" to "Codex").forEach { (id,title)->
                FilterChip(selected==id,onClick={if(selected!=id) choice=null;selected=id},label={Text(title)})
            } }
            OutlinedTextField(query,{query=it},singleLine=true,label={Text(stringResource(R.string.ui_search_models))})
            OutlinedButton(onClick={choice=null}) {Text(if(choice==null) "✓ " + stringResource(R.string.ui_default_model) else stringResource(R.string.ui_default_model))}
            Content(models,{revision++}) { all ->
                val shown=all.filter { it.contains(query,ignoreCase=true) }.distinct()
                LazyColumn(Modifier.heightIn(max=240.dp)) {
                    items(shown,key={it}) { id -> TextButton(onClick={choice=id}) {Text(if(id==choice) "✓ $id" else id)} }
                }
            }
        }
    },confirmButton={TextButton(onClick={pick(selected,choice)}){Text(stringResource(R.string.ui_done))}},
        dismissButton={TextButton(onClick=close){Text(stringResource(R.string.ui_cancel))}})
}
