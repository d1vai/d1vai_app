package ai.d1v.android.ui

import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.automirrored.outlined.ListAlt
import androidx.compose.material.icons.automirrored.outlined.ReceiptLong
import androidx.compose.material.icons.outlined.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import ai.d1v.android.R
import ai.d1v.android.data.*

/** Sends the user to the website and reads the screen again when they come back. */
@Composable private fun rememberCheckout(reload: () -> Unit): () -> Unit {
    val open = rememberWebPricing()
    var away by rememberSaveable { mutableStateOf(false) }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { if (away) { away = false; reload() } }
    return { away = true; open() }
}

@Composable private fun profileName(profile: String) = stringResource(when (profile.lowercase()) {
    "performance" -> R.string.account_performance
    "standard" -> R.string.account_standard
    else -> R.string.account_basic
})

/** Projects and workspace hours against the plan's limits. */
@Composable internal fun UsageLines(plan: BillingMembership, icons: Boolean = false) {
    val locale = accountLocale()
    UsageLine(stringResource(R.string.account_projects), plan.maxProjects?.let {
        stringResource(R.string.account_of, formatCount(plan.projects, locale), formatCount(it, locale))
    } ?: formatCount(plan.projects, locale), plan.projectsFraction, Icons.Outlined.Layers.takeIf { icons })
    val limit = plan.secondsLimit
    UsageLine(stringResource(R.string.account_hours), when {
        limit != null -> stringResource(R.string.account_hours_of, formatHours(plan.seconds.coerceAtMost(limit), locale), formatHours(limit, locale))
        plan.unlimitedHours -> stringResource(R.string.account_unlimited)
        else -> formatHours(plan.seconds, locale)
    }, plan.hoursFraction, Icons.Outlined.Schedule.takeIf { icons })
}

@Composable private fun UsageLine(label: String, value: String, fraction: Float?, icon: ImageVector?) {
    Column(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s)) {
            if (icon != null) Icon(icon, null, Modifier.size(16.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
            Text(label, Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Text(value, style = MaterialTheme.typography.bodyMedium)
        }
        // An unlimited allowance has no bar: there is nothing to fill.
        if (fraction != null) UsageBar(fraction)
    }
}

// ---- Plan & usage --------------------------------------------------------------------------

@Composable internal fun PlanScreen() {
    val shell = LocalShell.current
    val billing = billingService()
    val locale = accountLocale()
    val data = rememberLoadable("plan") { billing.membership() }
    val wallet = rememberLoadable("wallet") { billing.balances() }
    val orders = rememberLoadable("orders") { billing.orders() }
    val action = rememberAccountAction("renewal")
    var confirming by rememberKept("confirming") { mutableStateOf(false) }
    val reload = { data.reload(); wallet.reload(); orders.reload() }
    val checkout = rememberCheckout(reload)
    Page(stringResource(R.string.account_plan_usage), { shell.nav.pop() }) {
        Refreshable(data) { plan ->
            val order = orders.value?.latestSubscription()
            val subscribed = plan.plan != BillingPlan.Free && plan.source == "subscription"
            AccountColumn {
                Section(stringResource(R.string.account_current_plan)) {
                    Card {
                        Column(Modifier.fillMaxWidth().padding(Space.l), verticalArrangement = Arrangement.spacedBy(Space.xs)) {
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                                Text(plan.plan.displayName, style = MaterialTheme.typography.headlineSmall)
                                if (plan.source == "grant") StatusPill(stringResource(R.string.account_gift), Tone.Info, Icons.Rounded.CardGiftcard)
                            }
                            Text(sourceLine(plan), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        RowDivider()
                        ListRow(stringResource(if (plan.plan == BillingPlan.Free) R.string.account_upgrade else R.string.account_change_plan),
                            icon = Icons.Rounded.AutoAwesome) { shell.nav.push("account/pricing") }
                    }
                }
                Section(stringResource(R.string.account_usage_period),
                    billingDate(plan.periodEnd)?.let { stringResource(R.string.account_resets, formatDay(it, locale)) }) {
                    Card {
                        Column(Modifier.padding(Space.l), verticalArrangement = Arrangement.spacedBy(Space.l)) {
                            UsageLines(plan, icons = true)
                            if (plan.plan.features.limitedTime) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                                StatusPill(stringResource(R.string.account_limited), Tone.Warning)
                                Text(stringResource(R.string.account_may_change), style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                        }
                    }
                }
                Section(stringResource(R.string.account_included)) {
                    Card {
                        ListRow(stringResource(R.string.account_performance_label), icon = Icons.Outlined.Memory, value = profileName(plan.profile))
                        plan.storageGib?.let {
                            RowDivider(IconRowInset)
                            ListRow(stringResource(R.string.account_storage_label), icon = Icons.Outlined.Storage, value = stringResource(R.string.account_gb, it))
                        }
                    }
                }
                Section(stringResource(R.string.account_wallet_section), stringResource(R.string.account_wallet_footer)) {
                    Card {
                        val balances = wallet.value
                        if (balances == null) {
                            if (wallet.error != 0) ListRow(stringResource(R.string.ui_could_not_load), subtitle = stringResource(wallet.error),
                                icon = Icons.Rounded.CloudOff, subtitleLines = 4, trailing = { SmallButton(stringResource(R.string.ui_retry), onClick = wallet::reload) })
                            else ListRow(stringResource(R.string.account_total_balance), icon = Icons.Outlined.CreditCard, value = "…")
                        } else {
                            ListRow(stringResource(R.string.account_total_balance), icon = Icons.Outlined.CreditCard, value = formatUsd(balances.total, locale))
                            RowDivider(IconRowInset)
                            ListRow(stringResource(R.string.account_plan_credit), leading = { Spacer(Modifier.size(24.dp)) },
                                subtitle = billingDate(balances.expiringAt)?.takeIf { balances.expiring > 0 }
                                    ?.let { stringResource(R.string.account_expires, formatDay(it, locale)) },
                                value = formatUsd(balances.expiring, locale))
                            RowDivider(IconRowInset)
                            ListRow(stringResource(R.string.account_permanent_credit), leading = { Spacer(Modifier.size(24.dp)) },
                                subtitle = stringResource(R.string.account_never_expires), value = formatUsd(balances.permanent, locale))
                        }
                        RowDivider(IconRowInset)
                        ExternalRow(stringResource(R.string.account_add_credit), Icons.Rounded.AddCircleOutline, onClick = checkout)
                    }
                }
                Card {
                    ListRow(stringResource(R.string.account_ai_usage), icon = Icons.Rounded.BarChart) { shell.nav.push("account/usage") }
                    RowDivider(IconRowInset)
                    ListRow(stringResource(R.string.account_credit_history), icon = Icons.AutoMirrored.Outlined.ListAlt) { shell.nav.push("account/credits") }
                    RowDivider(IconRowInset)
                    ListRow(stringResource(R.string.account_order_history), icon = Icons.AutoMirrored.Outlined.ReceiptLong) { shell.nav.push("account/orders") }
                }
                // Stopping or resuming renewal depends on the order list.
                if (subscribed && orders.value == null && orders.error != 0) ErrorPanel(orders.error, orders::reload)
                if (subscribed && order != null) {
                    action.problem?.let { Banner(it.message(), Tone.Danger) }
                    if (order.boughtInStore) Footnote(stringResource(R.string.account_managed_elsewhere))
                    else Card {
                        val resume = order.status == "cancelled"
                        ListRow(stringResource(if (resume) R.string.account_resume_renewal else R.string.account_stop_renewing),
                            danger = !resume, enabled = !action.busy,
                            trailing = if (action.busy) ({ CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp) }) else ({})) {
                            if (resume) action.run { billing.resumePlan(); orders.reload(); data.reload(); shell.nav.changed() }
                            else confirming = true
                        }
                    }
                }
            }
        }
    }
    if (confirming) Confirm(stringResource(R.string.account_stop_title), stringResource(R.string.account_stop_message),
        stringResource(R.string.account_stop_renewing), danger = true, close = { confirming = false }) {
        confirming = false
        action.run { billing.cancelPlan(); orders.reload(); data.reload(); shell.nav.changed() }
    }
}

// ---- Pricing -------------------------------------------------------------------------------

private data class Pricing(
    val packages: List<BillingPackage>, val plan: BillingMembership, val activePeriod: BillingPeriod?, val boughtInStore: Boolean,
)

@Composable internal fun PricingScreen() {
    val shell = LocalShell.current
    val billing = billingService()
    val data = rememberLoadable("pricing") {
        val packages = billing.packages()
        val plan = billing.membership()
        // Without the order list the plan still compares; only the current billing period is unknown.
        val order = if (plan.plan == BillingPlan.Free) null else try {
            billing.orders().firstOrNull { !it.topUp && it.status == "paid" }
        } catch (e: java.io.IOException) { null }
        Pricing(packages, plan, order?.takeIf { it.plan == plan.plan }?.period, order?.boughtInStore == true && plan.source == "subscription")
    }
    val checkout = rememberCheckout(data::reload)
    var period by rememberSaveable { mutableStateOf<BillingPeriod?>(null) }
    Page(stringResource(R.string.account_plans), { shell.nav.pop() }) {
        Refreshable(data) { pricing ->
            val shown = period ?: pricing.activePeriod ?: BillingPeriod.Monthly
            val open = rememberLinkOpener()
            BoxWithConstraints(Modifier.fillMaxSize()) {
                val wide = maxWidth >= 720.dp
                AccountScroll(980.dp) {
                        Column(Modifier.fillMaxWidth().padding(horizontal = Space.s), horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(Space.s)) {
                            Text(stringResource(R.string.account_paywall_title), Modifier.semantics { heading() },
                                style = MaterialTheme.typography.headlineSmall, textAlign = TextAlign.Center)
                            Text(stringResource(R.string.account_paywall_subtitle), Modifier.widthIn(max = 480.dp),
                                style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
                        }
                        Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Segmented(listOf(BillingPeriod.Monthly to stringResource(R.string.account_monthly),
                                BillingPeriod.Yearly to stringResource(R.string.account_yearly)), shown, Modifier.widthIn(max = 320.dp)) { period = it }
                            listOfNotNull(pricing.packages.yearlySaving(BillingPlan.Build), pricing.packages.yearlySaving(BillingPlan.Launch)).maxOrNull()?.let {
                                Text(stringResource(R.string.account_save_up_to, it), style = MaterialTheme.typography.labelMedium,
                                    color = MaterialTheme.colorScheme.tertiary, textAlign = TextAlign.Center)
                            }
                        }
                        if (pricing.boughtInStore) Banner(stringResource(R.string.account_managed_elsewhere))
                        if (wide) Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(Space.m)) {
                            listOf(BillingPlan.Free, BillingPlan.Build, BillingPlan.Launch).forEach {
                                PlanCard(it, pricing, shown, checkout, Modifier.weight(1f))
                            }
                        } else listOf(BillingPlan.Launch, BillingPlan.Build, BillingPlan.Free).forEach {
                            PlanCard(it, pricing, shown, checkout, Modifier.fillMaxWidth())
                        }
                        Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
                            Text(stringResource(R.string.account_checkout_note), Modifier.widthIn(max = 480.dp),
                                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
                            FlowLinks(listOf(
                                stringResource(R.string.account_terms) to { shell.openWeb(TERMS_URL) },
                                stringResource(R.string.account_privacy) to { shell.openWeb(PRIVACY_URL) },
                            ))
                        }
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable private fun FlowLinks(links: List<Pair<String, () -> Unit>>) {
    FlowRow(horizontalArrangement = Arrangement.Center) {
        links.forEach { (label, open) -> TextButton(open) { Text(label, style = MaterialTheme.typography.bodySmall) } }
    }
}

@Composable private fun PlanCard(plan: BillingPlan, pricing: Pricing, period: BillingPeriod, checkout: () -> Unit, modifier: Modifier) {
    val locale = accountLocale()
    val c = MaterialTheme.colorScheme
    val features = plan.features
    val offer = pricing.packages.offer(plan, period)
    val current = pricing.plan.plan
    val change = BillingChange.of(plan, period, current, pricing.activePeriod)
    Card(modifier) {
        Column(Modifier.fillMaxWidth().padding(Space.l), verticalArrangement = Arrangement.spacedBy(Space.m)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                Text(plan.displayName, Modifier.semantics { heading() }, style = MaterialTheme.typography.titleLarge)
                if (plan == current) StatusPill(stringResource(R.string.account_current), Tone.Success, Icons.Rounded.Check)
                else if (plan == BillingPlan.Launch) StatusPill(stringResource(R.string.account_popular), Tone.Info, Icons.Rounded.Star)
            }
            when {
                offer != null -> Column {
                    Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(Space.xs)) {
                        Text(formatPrice(offer.cents, locale), style = MaterialTheme.typography.headlineLarge, maxLines = 1)
                        Text(stringResource(if (period == BillingPeriod.Yearly) R.string.account_per_year else R.string.account_per_month),
                            Modifier.padding(bottom = 5.dp), style = MaterialTheme.typography.bodyMedium, color = c.onSurfaceVariant)
                    }
                    if (period == BillingPeriod.Yearly) {
                        val saving = pricing.packages.yearlySaving(plan)?.let { stringResource(R.string.account_save, it) }
                        Text(stringResource(R.string.account_billed_yearly, formatUsd(offer.cents / 1200.0, locale)),
                            style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant)
                        if (saving != null) Text(saving, style = MaterialTheme.typography.labelMedium, color = c.tertiary)
                    }
                }
                plan == BillingPlan.Free -> Text(stringResource(R.string.account_free), style = MaterialTheme.typography.headlineLarge)
                else -> Text(stringResource(R.string.account_not_available), style = MaterialTheme.typography.bodyMedium, color = c.onSurfaceVariant)
            }
            if (offer != null && offer.creditCents > 0) {
                Banner(stringResource(R.string.account_includes_credit, formatPrice(offer.creditCents / period.months, locale)), Tone.Info,
                    icon = Icons.Outlined.CreditCard)
            } else if (plan == BillingPlan.Free) {
                Text(stringResource(R.string.account_pay_as_you_go), style = MaterialTheme.typography.bodyMedium, color = c.onSurfaceVariant)
            }
            Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
                Benefit(stringResource(R.string.account_n_projects, formatCount(features.projects.toLong(), locale)))
                Benefit(stringResource(if (features.computers == 1) R.string.account_one_computer else R.string.account_n_computers, features.computers))
                Benefit(features.hours?.let { stringResource(R.string.account_n_hours, it) } ?: stringResource(R.string.account_unlimited_hours),
                    features.limitedTime)
                Benefit(stringResource(R.string.account_containers, profileName(features.profile)))
                Benefit(stringResource(R.string.account_n_storage, features.storageGib))
            }
            if (offer != null && !pricing.boughtInStore) PlanAction(plan, period, change, checkout)
            else if (plan == BillingPlan.Free && current == BillingPlan.Free) Note(stringResource(R.string.account_your_plan))
        }
    }
}

@Composable private fun PlanAction(plan: BillingPlan, period: BillingPeriod, change: BillingChange, checkout: () -> Unit) {
    if (change == BillingChange.Current) { Note(stringResource(R.string.account_your_plan)); return }
    val label = when (change) {
        BillingChange.Subscribe -> stringResource(R.string.account_get, plan.displayName)
        BillingChange.Upgrade -> stringResource(R.string.account_upgrade_to, plan.displayName)
        BillingChange.Downgrade -> stringResource(R.string.account_switch_to, plan.displayName)
        else -> stringResource(if (period == BillingPeriod.Yearly) R.string.account_switch_yearly else R.string.account_switch_monthly)
    }
    val effect = when (change) {
        BillingChange.Upgrade -> R.string.account_immediately
        BillingChange.Downgrade -> R.string.account_period_end_effect
        BillingChange.SwitchPeriod -> R.string.account_renewal_effect
        else -> null
    }
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        // One main action on the screen: moving up to the recommended plan.
        if (plan == BillingPlan.Launch && (change == BillingChange.Subscribe || change == BillingChange.Upgrade))
            PrimaryButton(label, icon = Icons.AutoMirrored.Rounded.OpenInNew, onClick = checkout)
        else SecondaryButton(label, icon = Icons.AutoMirrored.Rounded.OpenInNew, onClick = checkout)
        if (effect != null) Note(stringResource(effect))
    }
}

@Composable private fun Note(text: String) = Text(text, Modifier.fillMaxWidth(), style = MaterialTheme.typography.bodySmall,
    color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)

@Composable private fun Benefit(text: String, limited: Boolean = false) {
    Row(horizontalArrangement = Arrangement.spacedBy(Space.s)) {
        Icon(Icons.Rounded.Check, null, Modifier.padding(top = 2.dp).size(16.dp), tint = MaterialTheme.colorScheme.primary)
        Column(verticalArrangement = Arrangement.spacedBy(Space.xs)) {
            Text(text, style = MaterialTheme.typography.bodyMedium)
            if (limited) StatusPill(stringResource(R.string.account_limited), Tone.Warning)
        }
    }
}
