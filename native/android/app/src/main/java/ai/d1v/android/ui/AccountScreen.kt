package ai.d1v.android.ui

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Assignment
import androidx.compose.material.icons.automirrored.outlined.MenuBook
import androidx.compose.material.icons.automirrored.rounded.HelpOutline
import androidx.compose.material.icons.outlined.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import ai.d1v.android.R
import ai.d1v.android.data.AccountUser
import ai.d1v.android.data.BillingMembership
import ai.d1v.android.data.BillingPlan
import ai.d1v.android.data.billingDate
import ai.d1v.android.update.AboutUpdates
import ai.d1v.android.update.UpdateDot

private const val DOCS_URL = "https://www.d1v.ai/docs"
internal const val PRIVACY_URL = "https://www.d1v.ai/docs/privacy-policy"
internal const val TERMS_URL = "https://www.d1v.ai/docs/terms-of-use"
private const val SUPPORT_URL = "mailto:support@d1v.ai"

/** Routes: account */
@Composable internal fun AccountRoutes(route: Route) {
    when (route.name.substringAfter('/', "")) {
        "profile" -> ProfileScreen()
        "delete" -> DeleteAccountScreen()
        "plan" -> PlanScreen()
        "pricing" -> PricingScreen()
        "usage" -> UsageScreen()
        "credits" -> CreditsScreen()
        "orders" -> OrdersScreen()
        "keys" -> ApiKeysScreen()
        "github" -> GitHubScreen()
        "invites" -> InvitesScreen()
        "settings" -> SettingsScreen()
        "about" -> AboutScreen()
        "licences" -> LicencesScreen()
        else -> AccountHome()
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable private fun AccountHome() {
    val shell = LocalShell.current
    val account = accountService()
    val billing = billingService()
    val user = rememberLoadable("user") { account.user() }
    val plan = rememberLoadable("plan") { billing.membership() }
    val wallet = rememberLoadable("wallet") { billing.balances() }
    val locale = accountLocale()
    var confirmSignOut by rememberKept("signOut") { mutableStateOf(false) }
    val all = listOf(user, plan, wallet)
    Column(Modifier.fillMaxSize()) {
        LargeTitle(stringResource(R.string.ui_account), Modifier.readableWidth())
        PullToRefreshBox(all.any { it.loading && it.value != null }, { all.forEach { it.reload() } }, Modifier.fillMaxSize()) {
            AccountColumn {
                Header(user.value, user.error, user::reload) { shell.nav.push("account/profile") }
                Card {
                    PlanSummary(plan.value, plan.error != 0) { shell.nav.push("account/plan") }
                    RowDivider(IconRowInset)
                    ListRow(stringResource(R.string.account_wallet), icon = Icons.Outlined.CreditCard,
                        value = wallet.value?.let { formatUsd(it.total, locale) } ?: if (wallet.error != 0) "—" else "…", trailing = {})
                }
                Card {
                    ListRow(stringResource(R.string.account_api_keys), icon = Icons.Outlined.Key) { shell.nav.push("account/keys") }
                    RowDivider(IconRowInset)
                    ListRow(stringResource(R.string.account_connected), icon = Icons.Rounded.Link) { shell.nav.push("account/github") }
                    RowDivider(IconRowInset)
                    ListRow(stringResource(R.string.account_invites), icon = Icons.Outlined.PersonAddAlt) { shell.nav.push("account/invites") }
                }
                AppearanceCard()
                HelpCard()
                Card {
                    ListRow(stringResource(R.string.ui_sign_out), danger = true) { confirmSignOut = true }
                }
            }
        }
    }
    if (confirmSignOut) Confirm(stringResource(R.string.ui_sign_out_confirm), stringResource(R.string.ui_sign_out_info),
        stringResource(R.string.ui_sign_out), danger = true, close = { confirmSignOut = false }) {
        confirmSignOut = false
        shell.signOut()
    }
}

/** Lines the large title up with the reading column on wide screens. */
private fun Modifier.readableWidth() = this.fillMaxWidth().wrapContentWidth(Alignment.CenterHorizontally).widthIn(max = Space.readable).fillMaxWidth()

@Composable private fun Header(user: AccountUser?, error: Int, retry: () -> Unit, open: () -> Unit) {
    Card {
        when {
            user != null -> Row(Modifier.fillMaxWidth()) {
                ListRow(user.profileName, subtitle = user.email.takeIf { it.isNotEmpty() && it != user.profileName }, subtitleLines = 1,
                    leading = { Avatar(user.picture, user.profileName, 52.dp) }, onClick = open)
            }
            error != 0 -> ListRow(stringResource(R.string.ui_could_not_load), subtitle = stringResource(error), icon = Icons.Rounded.CloudOff, subtitleLines = 4,
                trailing = { SmallButton(stringResource(R.string.ui_retry), onClick = retry) })
            else -> Row(Modifier.padding(Space.l), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.m)) {
                Skeleton(Modifier.size(52.dp))
                Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
                    Skeleton(Modifier.width(140.dp).height(14.dp)); Skeleton(Modifier.width(200.dp).height(11.dp))
                }
            }
        }
    }
}

/** The plan with how much of it is used. */
@Composable private fun PlanSummary(plan: BillingMembership?, failed: Boolean, open: () -> Unit) {
    Column {
        ListRow(stringResource(R.string.account_plan_usage), icon = Icons.AutoMirrored.Outlined.Assignment, subtitle = plan?.let { sourceLine(it) }, onClick = open,
            trailing = {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.xs)) {
                    if (plan != null) PlanBadge(plan.plan.displayName, plan.plan != BillingPlan.Free)
                    else if (!failed) Skeleton(Modifier.size(44.dp, 18.dp))
                    Chevron()
                }
            })
        if (plan != null) Column(Modifier.padding(start = IconRowInset, end = Space.l, bottom = Space.m), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            UsageLines(plan)
        }
    }
}

@Composable internal fun sourceLine(plan: BillingMembership): String {
    val locale = accountLocale()
    val until = billingDate(plan.expiresAt)?.let { formatDay(it, locale) }
    return when {
        plan.plan == BillingPlan.Free -> stringResource(R.string.account_free_line)
        plan.source == "grant" -> until?.let { stringResource(R.string.account_granted_until, it) } ?: stringResource(R.string.account_granted)
        until != null -> stringResource(R.string.account_period_ends, until)
        else -> stringResource(R.string.account_active_subscription)
    }
}

// ---- Settings ------------------------------------------------------------------------------

@Composable private fun SettingsScreen() {
    val nav = LocalShell.current.nav
    Page(stringResource(R.string.account_settings), { nav.pop() }) {
        AccountColumn {
            AppearanceCard()
            HelpCard()
        }
    }
}

@Composable private fun appearanceName(value: String) = stringResource(when (value) {
    "light" -> R.string.ui_light; "dark" -> R.string.ui_dark; else -> R.string.account_system_default
})

@Composable private fun AppearanceCard() {
    val shell = LocalShell.current
    val context = LocalContext.current
    val locale = accountLocale()
    var choosing by rememberKept("appearance") { mutableStateOf(false) }
    Card {
        ListRow(stringResource(R.string.account_appearance), icon = Icons.Rounded.Contrast, value = appearanceName(shell.appearance)) { choosing = true }
        // Per-app language is a system setting from Android 13.
        if (Build.VERSION.SDK_INT >= 33) {
            RowDivider(IconRowInset)
            ExternalRow(stringResource(R.string.account_language), Icons.Rounded.Language,
                value = locale.getDisplayName(locale).replaceFirstChar { it.titlecase(locale) }) { openLanguageSettings(context) }
        }
    }
    if (choosing) Sheet(stringResource(R.string.account_appearance), { choosing = false }) {
        Card(Modifier.padding(horizontal = Space.l)) {
            listOf("system", "light", "dark").forEachIndexed { index, value ->
                if (index > 0) RowDivider()
                ListRow(appearanceName(value), trailing = {
                    if (shell.appearance == value) Icon(Icons.Rounded.Check, null, Modifier.size(22.dp), tint = MaterialTheme.colorScheme.primary)
                    else Spacer(Modifier.size(22.dp))
                }) { shell.setAppearance(value); choosing = false }
            }
        }
        Spacer(Modifier.height(Space.xxl))
    }
}

private fun openLanguageSettings(context: Context) {
    val app = Uri.fromParts("package", context.packageName, null)
    runCatching {
        if (Build.VERSION.SDK_INT < 33) error("No per-app language")
        context.startActivity(Intent(Settings.ACTION_APP_LOCALE_SETTINGS, app))
    }.recoverCatching { context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, app)) }
}

@Composable private fun HelpCard() {
    val shell = LocalShell.current
    Card {
        ExternalRow(stringResource(R.string.account_help), Icons.AutoMirrored.Rounded.HelpOutline) { shell.openWeb(DOCS_URL) }
        RowDivider(IconRowInset)
        ListRow(stringResource(R.string.account_about), icon = Icons.Outlined.Info,
            trailing = { Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s)) { UpdateDot(); Chevron() } }) {
            shell.nav.push("account/about")
        }
    }
}

// ---- About ---------------------------------------------------------------------------------

private fun versionName(context: Context): String = runCatching {
    val info = context.packageManager.getPackageInfo(context.packageName, 0)
    @Suppress("DEPRECATION")
    val build = if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else info.versionCode.toLong()
    "${info.versionName} ($build)"
}.getOrDefault("")

@Composable private fun AboutScreen() {
    val shell = LocalShell.current
    val context = LocalContext.current
    val open = rememberLinkOpener()
    val noBrowser = stringResource(R.string.ui_error_browser)
    Page(stringResource(R.string.account_about), { shell.nav.pop() }) {
        AccountColumn {
            Card {
                Column(Modifier.fillMaxWidth().padding(Space.xl), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(Space.s)) {
                    BrandMark(68.dp)
                    Text("D1V", style = MaterialTheme.typography.headlineSmall)
                    Text(stringResource(R.string.account_version, versionName(context)), style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
                }
            }
            AboutUpdates()
            Card {
                ExternalRow(stringResource(R.string.account_help), Icons.AutoMirrored.Outlined.MenuBook) { shell.openWeb(DOCS_URL) }
                RowDivider(IconRowInset)
                ExternalRow(stringResource(R.string.account_support), Icons.Outlined.Email) { if (!open(SUPPORT_URL)) shell.say(noBrowser) }
            }
            Card {
                ExternalRow(stringResource(R.string.account_terms), Icons.Outlined.Description) { shell.openWeb(TERMS_URL) }
                RowDivider(IconRowInset)
                ExternalRow(stringResource(R.string.account_privacy), Icons.Outlined.PrivacyTip) { shell.openWeb(PRIVACY_URL) }
                RowDivider(IconRowInset)
                ListRow(stringResource(R.string.account_licences), icon = Icons.Outlined.Balance) { shell.nav.push("account/licences") }
            }
        }
    }
}

/** The libraries shipped in the app. Names and licence names are not translated. */
private val Libraries = listOf(
    "Android Jetpack and Compose" to "Apache License 2.0",
    "Kotlin and kotlinx.coroutines" to "Apache License 2.0",
    "OkHttp" to "Apache License 2.0",
    "Coil" to "Apache License 2.0",
    "commonmark-java" to "BSD 2-Clause License",
    "noise-java" to "MIT License",
    "xterm.js" to "MIT License",
)

@Composable private fun LicencesScreen() {
    val nav = LocalShell.current.nav
    Page(stringResource(R.string.account_licences), { nav.pop() }) {
        AccountColumn {
            Card {
                Libraries.forEachIndexed { index, (name, licence) ->
                    if (index > 0) RowDivider()
                    ListRow(name, subtitle = licence)
                }
            }
        }
    }
}
