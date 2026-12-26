package ai.d1v.android.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CreditCard
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import ai.d1v.android.R
import ai.d1v.android.data.PayOverview
import ai.d1v.android.data.PayProduct
import ai.d1v.android.data.PayTransaction
import ai.d1v.android.data.revenueDays
import java.time.format.DateTimeFormatter

@Composable internal fun PaymentsScreen(projectId: String) {
    val service = rememberProjectData()
    ProjectGate(projectId, stringResource(R.string.data_payments)) { project, loadable ->
        if (!project.hasPayments) {
            val action = rememberAction()
            Activation(Icons.Rounded.CreditCard, stringResource(R.string.data_payments_off), stringResource(R.string.data_payments_off_detail),
                stringResource(R.string.data_setup_payments), action) {
                action.run {
                    val updated = service.activatePayments(projectId)
                    if (updated != null) loadable.value = updated else loadable.reload()
                }
            }
        } else {
            val data = rememberLoadable(projectId, "pay") { service.payments(projectId) }
            Refreshable(data) { PaymentsBody(projectId, it) }
        }
    }
}

@Composable private fun PaymentsBody(projectId: String, data: PayOverview) {
    val locale = currentLocale()
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(Space.l), verticalArrangement = Arrangement.spacedBy(Space.m)) {
        data.metrics?.let { m ->
            item { Readable { Metrics(listOf(
                stringResource(R.string.data_revenue_30) to money(m.revenue, data.currency, locale),
                stringResource(R.string.data_customers) to compact(m.customers, locale),
                stringResource(R.string.data_products) to compact(m.products, locale),
                stringResource(R.string.data_pending_payouts) to money(m.pending, data.currency, locale),
            )) } }
        }
        val days = revenueDays(data.revenue)
        if (days.any { it.second > 0 }) item {
            val format = remember(locale) { DateTimeFormatter.ofPattern(android.text.format.DateFormat.getBestDateTimePattern(locale, "MMMd"), locale) }
            val points = days.map { (day, amount) -> ChartPoint(format.format(day), amount, detail = money(amount, data.currency, locale)) }
            Readable { Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
                SectionLabel(R.string.data_revenue)
                Card { BarChart(points, money(days.maxOf { it.second }, data.currency, locale), stringResource(R.string.data_revenue_chart), Modifier.padding(Space.l)) }
            } }
        }
        item { Readable { Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
            SectionLabel(R.string.data_products)
            Card {
                if (data.products.isEmpty()) CardNote(stringResource(R.string.data_no_products))
                data.products.forEachIndexed { i, product -> if (i > 0) RowDivider(); ProductRow(product) }
            }
        } } }
        item { Readable { Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
            SectionLabel(R.string.data_transactions)
            Card {
                if (data.transactions.isEmpty()) CardNote(stringResource(R.string.data_no_transactions))
                data.transactions.take(30).forEachIndexed { i, transaction -> if (i > 0) RowDivider(); TransactionRow(transaction) }
            }
        } } }
        item { Readable { WebCard(stringResource(R.string.data_payouts), stringResource(R.string.data_payouts_detail), projectId, "payment") } }
    }
}

/** Two lines at the left, a figure and a state at the right. */
@Composable private fun AmountRow(title: String, subtitle: String?, amount: String?, pill: (@Composable () -> Unit)?) {
    Row(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}.heightIn(min = 54.dp).padding(horizontal = Space.l, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.m)) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
            Text(title, style = MaterialTheme.typography.bodyLarge, maxLines = 2, overflow = TextOverflow.Ellipsis)
            if (!subtitle.isNullOrBlank()) Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
        Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(2.dp)) {
            if (amount != null) Text(amount, style = MaterialTheme.typography.bodyLarge)
            pill?.invoke()
        }
    }
}

@Composable private fun ProductRow(product: PayProduct) {
    val locale = currentLocale()
    val price = product.price?.let {
        val amount = money(it.amount, it.currency, locale)
        when (it.interval?.lowercase()) {
            "month" -> stringResource(R.string.data_per_month, amount)
            "year" -> stringResource(R.string.data_per_year, amount)
            "week" -> stringResource(R.string.data_per_week, amount)
            else -> amount
        }
    }
    AmountRow(product.name, product.summary, price,
        if (product.active) null else ({ StatusPill(stringResource(R.string.data_inactive)) }))
}

@Composable private fun TransactionRow(t: PayTransaction) {
    val detail = listOfNotNull(t.email.takeIf { t.product != null }, relativeTime(t.createdAt)).joinToString(" · ")
    val (label, tone) = when (t.status.lowercase()) {
        "succeeded", "success", "paid" -> stringResource(R.string.data_paid) to Tone.Success
        "pending", "processing" -> stringResource(R.string.data_pending) to Tone.Warning
        "failed" -> stringResource(R.string.data_failed) to Tone.Danger
        "canceled", "cancelled" -> stringResource(R.string.data_cancelled) to Tone.Neutral
        "refunded" -> stringResource(R.string.data_refunded) to Tone.Neutral
        else -> t.status.replace('_', ' ').replaceFirstChar(Char::uppercase) to Tone.Neutral
    }
    AmountRow(t.product ?: t.email ?: t.id, detail, money(t.amount, t.currency, currentLocale())) { StatusPill(label, tone) }
}
