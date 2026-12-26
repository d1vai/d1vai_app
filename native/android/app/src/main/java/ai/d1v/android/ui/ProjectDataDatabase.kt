package ai.d1v.android.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Storage
import androidx.compose.material.icons.outlined.TableChart
import androidx.compose.material.icons.outlined.Visibility
import androidx.compose.material.icons.rounded.AccountTree
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import ai.d1v.android.R
import ai.d1v.android.data.Table
import android.icu.text.MeasureFormat
import android.icu.util.Measure
import android.icu.util.MeasureUnit
import java.util.Locale

@Composable internal fun environmentName(environment: String) = stringResource(if (environment == "prod") R.string.data_prod else R.string.data_dev)

@Composable internal fun DatabaseScreen(projectId: String) {
    val service = rememberProjectData()
    ProjectGate(projectId, stringResource(R.string.data_database)) { project, loadable ->
        if (!project.hasDatabase) {
            val action = rememberAction()
            Activation(Icons.Outlined.Storage, stringResource(R.string.data_no_database), stringResource(R.string.data_no_database_detail),
                stringResource(R.string.data_setup_database), action) {
                action.run {
                    val updated = service.activateDatabase(projectId)
                    if (updated != null) loadable.value = updated else loadable.reload()
                }
            }
        } else Database(projectId)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable private fun Database(projectId: String) {
    val service = rememberProjectData()
    val nav = LocalShell.current.nav
    var environment by rememberKept("environment") { mutableStateOf("dev") }
    val chosen = environment
    val tables = rememberLoadable(projectId, "tables", chosen) { service.tables(projectId, chosen) }
    val branches = rememberLoadable(projectId, "branches", chosen) { service.databaseBranches(projectId, chosen) }
    // Wrapped, because a project may report no usage at all.
    val usage = rememberLoadable(projectId, "usage") { listOf(service.databaseUsage(projectId)) }
    Column {
        Readable {
            Segmented(listOf("dev" to environmentName("dev"), "prod" to environmentName("prod")), environment,
                Modifier.padding(horizontal = Space.l, vertical = Space.s)) { environment = it }
        }
        val list = tables.value
        PullToRefreshBox(isRefreshing = tables.loading && list != null, onRefresh = { tables.reload(); branches.reload(); usage.reload() },
            modifier = Modifier.fillMaxSize()) {
            when {
                list == null && tables.loading -> SkeletonRows()
                list == null -> FailedState(tables.error, tables::reload)
                else -> LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(Space.l), verticalArrangement = Arrangement.spacedBy(Space.m)) {
                    if (tables.error != 0) item {
                        Readable { Banner(stringResource(tables.error), Tone.Danger, action = stringResource(R.string.ui_retry), onAction = tables::reload) }
                    }
                    item { Readable { Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
                        SectionLabel(R.string.data_tables)
                        Card {
                            if (list.isEmpty()) CardNote(stringResource(R.string.data_no_tables))
                            list.forEachIndexed { i, table ->
                                if (i > 0) RowDivider(IconRowInset)
                                TableRow(table) { nav.push("data/table", projectId, table.schema, table.name, chosen) }
                            }
                        }
                    } } }
                    branches.value?.takeIf { it.isNotEmpty() }?.let { items ->
                        item { Readable { Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
                            SectionLabel(R.string.data_branches)
                            Card {
                                items.forEachIndexed { i, branch ->
                                    if (i > 0) RowDivider(IconRowInset)
                                    ListRow(branch.name, icon = Icons.Rounded.AccountTree, trailing = {
                                        if (branch.primary) StatusPill(stringResource(R.string.data_primary), Tone.Info)
                                    })
                                }
                            }
                        } } }
                    }
                    usage.value?.firstOrNull()?.let { u ->
                        item { Readable { Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
                            SectionLabel(R.string.data_usage_month)
                            Card {
                                ValueRow(stringResource(R.string.data_compute_time), duration(u.computeSeconds.toLong(), currentLocale()))
                                RowDivider()
                                ValueRow(stringResource(R.string.data_data_transfer), bytes(u.transferBytes.toLong()))
                            }
                        } } }
                    }
                    item { Readable { WebCard(stringResource(R.string.data_migrations), stringResource(R.string.data_migrations_detail), projectId, "database") } }
                }
            }
        }
    }
}

@Composable private fun TableRow(table: Table, open: () -> Unit) {
    val locale = currentLocale()
    val details = listOfNotNull(
        stringResource(R.string.data_columns, table.columns.size),
        table.rowCount?.let { stringResource(R.string.data_rows, java.text.NumberFormat.getIntegerInstance(locale).format(it)) },
        if (table.isView) stringResource(R.string.data_view) else null,
    ).joinToString(" · ")
    ListRow(table.label, subtitle = details, icon = if (table.isView) Icons.Outlined.Visibility else Icons.Outlined.TableChart, onClick = open)
}

/** "4 hr, 18 min": hours, minutes and seconds, without the zero parts. */
internal fun duration(seconds: Long, locale: Locale): String {
    val parts = listOf(seconds / 3600 to MeasureUnit.HOUR, seconds % 3600 / 60 to MeasureUnit.MINUTE, seconds % 60 to MeasureUnit.SECOND)
        .filter { it.first > 0 }.map { Measure(it.first, it.second) }
        .ifEmpty { listOf(Measure(0, MeasureUnit.SECOND)) }
    return MeasureFormat.getInstance(locale, MeasureFormat.FormatWidth.SHORT).formatMeasures(*parts.toTypedArray())
}
