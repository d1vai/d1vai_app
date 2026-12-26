package ai.d1v.android.ui

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.interaction.DragInteraction
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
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
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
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
    val focus=LocalFocusManager.current
    val nearPx=with(LocalDensity.current){72.dp.roundToPx()}
    var followTail by remember { mutableStateOf(true) }
    var userScrollSeen by remember { mutableStateOf(false) }
    val hasMore by remember { derivedStateOf { list.canScrollForward } }
    val scrollConnection=remember(list) { object: NestedScrollConnection {
        override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
            // A finger, mouse wheel or accessibility input must win over live output.
            if(source==NestedScrollSource.UserInput && available.y!=0f) { followTail=false; userScrollSeen=true }
            return Offset.Zero
        }
    } }
    LaunchedEffect(list) {
        list.interactionSource.interactions.collect {
            if(it is DragInteraction.Start) { followTail=false; userScrollSeen=true }
        }
    }
    // Follow viewport measurements, not raw character counters. Geometry also changes when the
    // keyboard opens, a code block wraps, or the last streamed row grows beyond one viewport.
    LaunchedEffect(list,nearPx) {
        snapshotFlow { Triple(list.isScrollInProgress,followTail,tailGeometry(list)) }.collect { (moving,_,geometry) ->
            if(moving) {
                if(list.isScrollInProgress) { followTail=false; userScrollSeen=true }
            } else if(followTail && geometry.count>0 && !geometry.atEnd) {
                // A layoutInfo snapshot can be delivered while LazyColumn is measuring. Do not
                // call scrollToItem/scrollBy here: they force a nested measure and Compose throws.
                // Wait for the next frame, re-check the reading intent, and request the position
                // for the next normal remeasure (Foundation 1.7+, no forceRemeasure).
                withFrameNanos { }
                if(followTail && !list.isScrollInProgress) requestLatest(list)
            } else if(!followTail && userScrollSeen && !list.isScrollInProgress) {
                // Only a user's completed scroll may re-enable following. Paging/history updates
                // and image/IME geometry changes must not silently jump an older reading position.
                followTail=geometry.nearEnd(nearPx)
                userScrollSeen=false
            }
        }
    }
    Column(Modifier.fillMaxSize().testTag("chat:$project")) {
        Readable {
            Column(Modifier.fillMaxWidth().padding(horizontal=Space.l,vertical=Space.xs),verticalArrangement=Arrangement.spacedBy(Space.xs)) {
                if(state.error!=0) ErrorPanel(state.error)
                if(state.interrupted)
                    Surface(shape=MaterialTheme.shapes.small,color=MaterialTheme.colorScheme.surfaceContainer) {
                        Row(Modifier.fillMaxWidth().padding(start=Space.m,end=Space.s),verticalAlignment=Alignment.CenterVertically) {
                            Text(stringResource(R.string.ui_disconnected),Modifier.weight(1f),style=MaterialTheme.typography.bodySmall)
                            TextButton(onClick=controller::refresh, enabled=!state.loading){Text(stringResource(R.string.ui_resume))}
                        }
                    }
                when(state.handoff) {
                    "dropped" -> R.string.ui_handoff_dropped
                    "condensed" -> R.string.ui_handoff_condensed
                    "carried" -> R.string.ui_handoff_carried
                    else -> null
                }?.let {
                    StatusPill(stringResource(it))
                }
                if(state.loading) Progress()
            }
        }
        Box(Modifier.weight(1f).fillMaxWidth()) {
            Readable(Modifier.fillMaxSize()) {
                LazyColumn(Modifier.fillMaxSize().nestedScroll(scrollConnection),state=list,
                    contentPadding=PaddingValues(horizontal=Space.l,vertical=Space.l),
                    verticalArrangement=Arrangement.spacedBy(Space.xl)) {
                    if(state.hasEarlier) item(key="paging"){
                        Box(Modifier.fillMaxWidth(),contentAlignment=Alignment.Center) {
                            TextButton(onClick={followTail=false;userScrollSeen=false;controller.earlier()},enabled=!state.paging){
                                Text(stringResource(R.string.ui_earlier))
                            }
                        }
                    }
                    if(state.rows.isEmpty() && !state.loading && !state.interrupted) item(key="empty"){
                        EmptyPanel(R.string.ui_empty_chat,R.string.ui_chat_hint)
                    }
                    items(state.rows,key={"message:"+it.id},contentType={it.role}) { row -> TranscriptMessage(row) }
                }
            }
            if(!followTail && hasMore) FilledTonalButton(onClick={userScrollSeen=false;followTail=true},modifier=Modifier.align(Alignment.BottomCenter)
                .padding(bottom=Space.s).testTag("jump-latest"),shape=MaterialTheme.shapes.small) {
                Text(stringResource(R.string.ui_jump_latest))
            }
        }
        Surface(color=MaterialTheme.colorScheme.surfaceContainerLow,tonalElevation=0.dp) {
            // Keep actions reachable even when the IME plus a large system font leaves a
            // very short landscape viewport. This scroll region is independent of transcript.
            Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState())) {
                HorizontalDivider()
                Readable {
                    Column(Modifier.fillMaxWidth().padding(horizontal=Space.m,vertical=Space.s),
                        verticalArrangement=Arrangement.spacedBy(Space.s)) {
                        if(imageError) ErrorPanel(R.string.ui_invalid_image)
                        if(image!=null) Row(verticalAlignment=Alignment.CenterVertically) {
                            Text(stringResource(R.string.ui_image_ready),Modifier.weight(1f),style=MaterialTheme.typography.bodySmall)
                            TextButton(onClick={image=null},enabled=!state.sending){Text(stringResource(R.string.ui_remove))}
                        }
                        if(state.active!=null || state.sending) StatusPill(stringResource(R.string.ui_received))
                        Surface(shape=MaterialTheme.shapes.medium,color=MaterialTheme.colorScheme.surfaceContainerLowest,
                            border=BorderStroke(1.dp,MaterialTheme.colorScheme.outlineVariant)) {
                            Column(Modifier.fillMaxWidth().padding(Space.s)) {
                                OutlinedTextField(draft,{draft=it}, label={Text(stringResource(R.string.ui_compose))}, maxLines=4,
                                    modifier=Modifier.fillMaxWidth().testTag("composer"),enabled=!state.sending,
                                    shape=MaterialTheme.shapes.small,textStyle=MaterialTheme.typography.bodyLarge)
                                Row(Modifier.fillMaxWidth(),verticalAlignment=Alignment.CenterVertically,
                                    horizontalArrangement=Arrangement.spacedBy(Space.xs)) {
                                    TextButton(onClick={choose=true},enabled=!state.sending,modifier=Modifier.weight(1f)) {
                                        Column(Modifier.fillMaxWidth()) {
                                            Text(if(engine=="claude") "Claude Code" else "Codex",style=MaterialTheme.typography.labelLarge,
                                                maxLines=1,overflow=TextOverflow.Ellipsis)
                                            Text(model ?: stringResource(R.string.ui_default_model),style=MaterialTheme.typography.labelMedium,
                                                maxLines=1,overflow=TextOverflow.Ellipsis)
                                        }
                                    }
                                    if(state.active!=null) OutlinedButton(onClick=controller::stop,enabled=!state.sending,
                                        modifier=Modifier.heightIn(min=48.dp),shape=MaterialTheme.shapes.small){Text(stringResource(R.string.ui_stop))}
                                    else Button(onClick={
                                        val selectedImage=image
                                        val preparation: (suspend (String)->String)? = if(selectedImage!=null && api is ImageUploadApi)
                                            { text -> selectedImage.attach(text,api) } else null
                                        focus.clearFocus()
                                        controller.send(draft,engine,model,preparation){draft="";image=null;userScrollSeen=false;followTail=true}
                                    },enabled=(draft.isNotBlank() || image!=null)&&!picking&&!state.sending&&!state.loading&&!state.interrupted,
                                        modifier=Modifier.heightIn(min=48.dp),shape=MaterialTheme.shapes.small) { Text(stringResource(R.string.ui_send)) }
                                }
                                if(api is ImageUploadApi) TextButton(enabled=!state.sending && !picking,onClick={picker.launch("image/*")}) {
                                    Text(stringResource(R.string.ui_add_image))
                                }
                            }
                        }
                    }
                }
            }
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
        Column(Modifier.verticalScroll(rememberScrollState()),verticalArrangement=Arrangement.spacedBy(4.dp)) {
            Text(stringResource(R.string.ui_engine),style=MaterialTheme.typography.labelLarge)
            Row(Modifier.horizontalScroll(rememberScrollState()),horizontalArrangement=Arrangement.spacedBy(6.dp)) { listOf("claude" to "Claude Code", "codex" to "Codex").forEach { (id,title)->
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

internal data class TailGeometry(val count:Int,val lastVisible:Int,val overflow:Int) {
    val atEnd get()=count==0 || (lastVisible==count-1 && overflow<=0)
    fun nearEnd(threshold:Int)=count>0 && lastVisible==count-1 && overflow<=threshold
}

private fun tailGeometry(list:LazyListState):TailGeometry {
    val layout=list.layoutInfo
    val last=layout.visibleItemsInfo.lastOrNull()
    return TailGeometry(layout.totalItemsCount,last?.index ?: -1,
        last?.let { it.offset+it.size+layout.afterContentPadding-layout.viewportEndOffset } ?: Int.MAX_VALUE)
}

/** Position a long final item at its actual bottom, not just its first visible line. */
internal fun tailItemOffset(itemSize:Int,viewportEnd:Int,afterPadding:Int):Int =
    (itemSize.toLong()+afterPadding.toLong()-viewportEnd.toLong()).coerceIn(0,Int.MAX_VALUE.toLong()).toInt()

private fun requestLatest(list:LazyListState) {
    val layout=list.layoutInfo
    val finalIndex=layout.totalItemsCount-1
    if(finalIndex<0 || !list.canScrollForward || list.isScrollInProgress) return
    val last=layout.visibleItemsInfo.lastOrNull()
    val offset=if(last?.index==finalIndex) {
        tailItemOffset(last.size,layout.viewportEndOffset,layout.afterContentPadding)
    } else 0
    // First request exposes a not-yet-visible final item. A subsequent normal measurement
    // supplies its height and, for oversized messages, requests just the required offset.
    list.requestScrollToItem(finalIndex,offset)
}

/** Routes: chat(id, name) */
@Composable internal fun ChatRoutes(route: Route) {
    val shell = LocalShell.current
    Page(route.arg(1).ifBlank { stringResource(R.string.ui_chat) }, { shell.nav.pop() }) { ChatScreen(shell.api, route.arg(0)) }
}
