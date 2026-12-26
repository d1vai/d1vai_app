package ai.d1v.android.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.Alignment
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import ai.d1v.android.R
import ai.d1v.android.data.*

private fun CatalogKind.label() = when(this) {
    CatalogKind.POSTS -> R.string.ui_posts
    CatalogKind.COMPONENTS -> R.string.ui_components
    CatalogKind.SKILLS -> R.string.ui_skills
}

@Composable internal fun Community(api:CommunityCatalogApi, back:()->Unit) {
    var kind by rememberSaveable { mutableStateOf(CatalogKind.POSTS) }
    var query by rememberSaveable { mutableStateOf("") }
    var page by rememberSaveable { mutableIntStateOf(0) }
    var revision by remember { mutableIntStateOf(0) }
    var selected by remember { mutableStateOf<CatalogItem?>(null) }
    var search by rememberSaveable { mutableStateOf("") }
    val navigateBack = { if (selected!=null) selected=null else back() }
    BackHandler { navigateBack() }
    Readable(Modifier.fillMaxSize()) {
    Column(Modifier.fillMaxSize().padding(horizontal=Space.l),verticalArrangement=Arrangement.spacedBy(Space.s)) {
        Heading(R.string.ui_community,back=navigateBack)
        val chosen=selected
        if(chosen!=null) {
            val record = if(kind==CatalogKind.POSTS && chosen.slug.isNotBlank())
                load(api,chosen.slug,revision){api.catalogPost(chosen.slug)}
            else Resource.Ready(chosen)
            Content(record,{revision++}) { item ->
                Column(Modifier.verticalScroll(rememberScrollState()),verticalArrangement=Arrangement.spacedBy(8.dp)) {
                    Text(item.title,style=MaterialTheme.typography.headlineSmall)
                    if(item.author.isNotBlank()) Text(item.author,style=MaterialTheme.typography.labelLarge)
                    Text(item.summary)
                    if(item.content.isNotBlank() && item.content != item.summary) Text(item.content)
                }
            }
        } else {
            Row(Modifier.horizontalScroll(rememberScrollState()),horizontalArrangement=Arrangement.spacedBy(6.dp)){
                CatalogKind.entries.forEach { k ->
                    FilterChip(kind==k,onClick={kind=k;page=0},label={Text(stringResource(k.label()))})
                }
            }
            Row(horizontalArrangement=Arrangement.spacedBy(Space.s),verticalAlignment=Alignment.CenterVertically) {
                OutlinedTextField(search,{search=it},singleLine=true,modifier=Modifier.weight(1f),label={Text(stringResource(R.string.ui_search_community))})
                TextButton(onClick={query=search.trim();page=0;revision++}) {Text(stringResource(R.string.ui_find))}
            }
            val list=load(api,kind,query,page,revision){api.catalog(kind,query,offset=page*30,limit=30)}
            Content(list,{revision++}) { records ->
                if(records.isEmpty()) Text(stringResource(R.string.ui_no_records))
                LazyColumn(modifier=Modifier.weight(1f),verticalArrangement=Arrangement.spacedBy(Space.s),contentPadding=PaddingValues(vertical=Space.s)) {
                    items(records.distinctBy{it.id},key={it.id}) { item ->
                        GroupSurface {
                            Column(Modifier.fillMaxWidth().clickable { selected=item }.padding(Space.l),
                                verticalArrangement=Arrangement.spacedBy(Space.s)) {
                                if(item.author.isNotBlank()) Text(item.author,style=MaterialTheme.typography.labelMedium,
                                    color=MaterialTheme.colorScheme.onSurfaceVariant)
                                Row(verticalAlignment=Alignment.CenterVertically) {
                                    Text(item.title,Modifier.weight(1f),style=MaterialTheme.typography.titleMedium)
                                    Chevron()
                                }
                                if(item.summary.isNotBlank()) Text(item.summary,style=MaterialTheme.typography.bodyMedium,
                                    maxLines=3,overflow=TextOverflow.Ellipsis)
                            }
                        }
                    }
                }
                Row(Modifier.fillMaxWidth(),horizontalArrangement=Arrangement.SpaceBetween){
                    TextButton(onClick={page--},enabled=page>0){Text(stringResource(R.string.ui_previous_page))}
                    TextButton(onClick={page++},enabled=records.size>=30){Text(stringResource(R.string.ui_next_page))}
                }
            }
        }
    }
    }
}
