package ai.d1v.android.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ReceiptLong
import androidx.compose.material.icons.outlined.CreditCard
import androidx.compose.material.icons.rounded.BarChart
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import ai.d1v.android.R
import ai.d1v.android.data.*
import java.time.Instant
import java.time.LocalDate
import java.time.format.TextStyle
import java.util.Locale
import kotlin.math.abs

/** A name with a grey line, and an amount with its state on the right. */
@Composable private fun AmountRow(title: String, detail: String, amount: String, amountColor: androidx.compose.ui.graphics.Color = MaterialTheme.colorScheme.onSurface,
    state: (@Composable () -> Unit)? = null) {
    Row(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}.padding(horizontal = Space.l, vertical = Space.m),
        horizontalArrangement = Arrangement.spacedBy(Space.m)) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, style = MaterialTheme.typography.bodyLarge)
            if (detail.isNotEmpty()) Text(detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(Space.xs)) {
            Text(amount, style = MaterialTheme.typography.bodyLarge, color = amountColor)
            state?.invoke()
        }
    }
}

/** A list screen of rows in one card, with its empty state. */
@Composable private fun <T> HistoryPage(title: String, data: Loadable<List<T>>, empty: @Composable () -> Unit, row: @Composable (T) -> Unit) {
    val nav = LocalShell.current.nav
    Page(title, { nav.pop() }) {
        Refreshable(data) { items ->
            AccountColumn {
                if (items.isEmpty()) empty()
                else Card {
                    items.forEachIndexed { index, item ->
                        if (index > 0) RowDivider()
                        row(item)
                    }
                }
            }
        }
    }
}

@Composable internal fun CreditsScreen() {
    val billing = billingService()
    val locale = accountLocale()
    val data = rememberLoadable("credits") { billing.credits() }
    HistoryPage(stringResource(R.string.account_credit_history), data, {
        EmptyState(Icons.Outlined.CreditCard, stringResource(R.string.account_no_credit), stringResource(R.string.account_no_credit_detail))
    }) { item ->
        val expires = billingDate(item.expiresAt)
        val detail = listOfNotNull(
            billingDate(item.issuedAt)?.let { formatDay(it, locale) },
            when {
                expires != null -> stringResource(if (expires < Instant.now()) R.string.account_expired else R.string.account_expires, formatDay(expires, locale))
                !item.expiring -> stringResource(R.string.account_never_expires)
                else -> null
            },
        ).joinToString(" · ")
        AmountRow(stringResource(when (item.kind) {
            BillingCredit.Kind.Subscription -> R.string.account_plan_credit
            BillingCredit.Kind.TopUp -> R.string.account_topup
            BillingCredit.Kind.Gift -> R.string.account_gift_credit
            BillingCredit.Kind.Refund -> R.string.account_refund
            BillingCredit.Kind.Other -> R.string.account_credit
        }), detail, (if (item.amount >= 0) "+" else "−") + formatUsd(abs(item.amount), locale),
            if (item.amount >= 0) MaterialTheme.colorScheme.tertiary else MaterialTheme.colorScheme.onSurface)
    }
}

@Composable internal fun OrdersScreen() {
    val billing = billingService()
    val locale = accountLocale()
    val data = rememberLoadable("orders") { billing.orders() }
    HistoryPage(stringResource(R.string.account_order_history), data, {
        EmptyState(Icons.AutoMirrored.Outlined.ReceiptLong, stringResource(R.string.account_no_orders), stringResource(R.string.account_no_orders_detail))
    }) { item ->
        val plan = item.plan
        val title = when {
            item.topUp -> stringResource(R.string.account_topup)
            plan == null -> item.packageName
            item.period == null -> plan.displayName
            else -> stringResource(R.string.account_order_name, plan.displayName,
                stringResource(if (item.period == BillingPeriod.Yearly) R.string.account_yearly else R.string.account_monthly))
        }
        AmountRow(title, billingDate(item.createdAt)?.let { formatDay(it, locale) }.orEmpty(),
            formatMoney(item.cents / 100.0, item.currency, locale)) {
            orderState(item.status)?.let { (label, tone) -> StatusPill(stringResource(label), tone) }
        }
    }
}

/** Unknown states are not shown rather than printed as the server spells them. */
internal fun orderState(status: String): Pair<Int, Tone>? = when (status) {
    "paid" -> R.string.account_paid to Tone.Success
    "cancelled", "canceled" -> R.string.account_cancelled to Tone.Neutral
    "past_due", "failed", "unpaid" -> R.string.account_payment_failed to Tone.Danger
    "pending", "processing", "incomplete" -> R.string.account_pending to Tone.Warning
    "refunded" -> R.string.account_refunded to Tone.Neutral
    else -> null
}

// ---- AI usage ------------------------------------------------------------------------------

@Composable internal fun UsageScreen() {
    val nav = LocalShell.current.nav
    val billing = billingService()
    var months by rememberSaveable { mutableIntStateOf(6) }
    val data = rememberLoadable("usage", months) { billing.usage(months) }
    Page(stringResource(R.string.account_ai_usage), { nav.pop() }) {
        Box(Modifier.fillMaxWidth().padding(horizontal = Space.l, vertical = Space.s), contentAlignment = Alignment.Center) {
            Segmented(listOf(3 to stringResource(R.string.account_3_months), 6 to stringResource(R.string.account_6_months),
                12 to stringResource(R.string.account_12_months)), months, Modifier.widthIn(max = Space.readable)) { months = it }
        }
        Refreshable(data) { usage ->
            AccountColumn {
                val ranked = usage.ranked
                if (ranked.isEmpty()) EmptyState(Icons.Rounded.BarChart, stringResource(R.string.account_no_usage), stringResource(R.string.account_no_usage_detail))
                else UsageContent(usage, months)
            }
        }
    }
}

@Composable private fun ColumnScope.UsageContent(usage: BillingUsage, months: Int) {
    val locale = accountLocale()
    Section(stringResource(R.string.account_cost_by_month)) {
        Card {
            Column(Modifier.padding(Space.l), verticalArrangement = Arrangement.spacedBy(Space.l)) {
                Column {
                    Text(formatUsd(usage.cost, locale), style = MaterialTheme.typography.headlineMedium)
                    Text(stringResource(R.string.account_tokens, formatTokens(usage.tokensIn, locale), formatTokens(usage.tokensOut, locale)),
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                CostChart(usage.monthlyTotals(months), locale)
            }
        }
    }
    Section(stringResource(R.string.account_by_project), stringResource(R.string.account_usage_footer)) {
        Card {
            usage.ranked.forEachIndexed { index, project ->
                if (index > 0) RowDivider()
                AmountRow(project.name.ifEmpty { project.id },
                    stringResource(R.string.account_tokens, formatTokens(project.tokensIn, locale), formatTokens(project.tokensOut, locale)),
                    formatUsd(project.cost, locale),
                    state = if (project.archived) ({ StatusPill(stringResource(R.string.account_archived)) }) else null)
            }
        }
    }
}

@Composable private fun CostChart(totals: List<BillingMonth>, locale: Locale) {
    val top = totals.maxOfOrNull { it.cost }?.takeIf { it > 0 } ?: 1.0
    val crowded = totals.size > 6
    Row(Modifier.fillMaxWidth().height(172.dp), horizontalArrangement = Arrangement.spacedBy(if (crowded) 4.dp else Space.m), verticalAlignment = Alignment.Bottom) {
        totals.forEachIndexed { index, month ->
            val name = LocalDate.of(month.year, month.month, 1).month.getDisplayName(TextStyle.SHORT_STANDALONE, locale)
            val cost = formatUsd(month.cost, locale)
            Column(Modifier.weight(1f).fillMaxHeight().clearAndSetSemantics { contentDescription = "$name $cost" },
                horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(Space.xs, Alignment.Bottom)) {
                if (!crowded) Text(formatUsd(month.cost, locale, 0), style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
                Box(Modifier.fillMaxWidth().widthIn(max = 44.dp).height((120 * (month.cost / top).toFloat()).dp.coerceAtLeast(3.dp))
                    .background(if (month.cost > 0) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.surfaceContainerHigh,
                        RoundedCornerShape(6.dp)))
                // Every other month is named when there are twelve of them; the newest always is.
                Text(if (!crowded || (totals.lastIndex - index) % 2 == 0) name else " ", style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, softWrap = false,
                    overflow = androidx.compose.ui.text.style.TextOverflow.Visible, textAlign = TextAlign.Center)
            }
        }
    }
}
