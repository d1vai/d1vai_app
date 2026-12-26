package ai.d1v.android.screens

import androidx.compose.ui.test.*
import org.junit.Assert.assertTrue
import org.junit.Test

class AccountShots : Shots() {
    private fun page(look: Look, name: String, route: String, expect: String) {
        look(look); open(route); compose.onAllNodesWithText(expect, substring = true).onFirst().assertExists(); shot("account-$name")
        assertNothingMissing()
    }
    private fun tap(text: String) {
        val node = compose.onAllNodesWithText(text).onFirst()
        runCatching { node.performScrollTo() } // Sheets and bars do not scroll.
        node.performClick(); settle()
    }
    private fun scroll(text: String) { compose.onAllNodesWithText(text, substring = true).onFirst().performScrollTo(); settle(200) }

    @Test fun home() {
        page(Look.Light, "home", "account", "Alex Chen"); scroll("Sign out"); shot("account-home-end")
        tap("Appearance"); shot("account-appearance")
    }
    @Test fun homeSignOut() { look(Look.Light); open("account"); tap("Sign out"); shot("account-signout") }
    @Test fun homeChinese() { page(Look.Chinese, "home-zh", "account", "套餐与用量") }
    @Test fun homeDark() { page(Look.Dark, "home-dark", "account", "Plan & Usage") }
    @Test fun homeSmall() { page(Look.Small, "home-ja", "account", "プランと使用量") }
    @Test fun homeTablet() { page(Look.Tablet, "home-tablet", "account", "Alex Chen") }
    @Test fun homeFailed() {
        listOf("/api/user/info", "/api/user/membership", "/api/wallet/balances").forEach { demo.on("GET", it) { throw java.io.IOException("off") } }
        look(Look.Light); open("account"); compose.onNodeWithText("Sign out").assertExists(); shot("account-home-failed")
    }

    @Test fun profile() {
        page(Look.Light, "profile", "account/profile", "Sign-in"); scroll("Delete Account"); shot("account-profile-end")
    }
    @Test fun profileChinese() { page(Look.Chinese, "profile-zh", "account/profile", "登录方式") }
    @Test fun emailSheet() { look(Look.Light); open("account/profile"); tap("Change Email…"); shot("account-email") }
    @Test fun passwordSheet() { look(Look.Light); open("account/profile"); tap("Set Password…"); shot("account-password") }
    @Test fun saveSendsOnlyChanges() {
        var sent = ""
        demo.on("PUT", "/api/user/info") { sent = it.body; "null" }
        look(Look.Light); open("account/profile")
        compose.onNodeWithContentDescription("Industry").performScrollTo().performTextReplacement("Flowers"); settle(200)
        tap("Save changes")
        assertTrue(sent, sent == """{"industry":"Flowers"}""")
    }
    @Test fun delete() {
        page(Look.Light, "delete", "account/delete", "permanently removes")
        tap("Email Me a Confirmation Code"); compose.onNodeWithText("Delete Account Permanently").assertIsNotEnabled(); shot("account-delete-code")
        compose.onNodeWithContentDescription("Confirmation code").performTextInput("123456")
        compose.onNodeWithContentDescription("Type DELETE to confirm.").performTextInput("delete"); settle(200)
        tap("Delete Account Permanently"); shot("account-delete-ask")
    }

    @Test fun plan() {
        page(Look.Light, "plan", "account/plan", "Current plan"); scroll("Add Credit"); shot("account-plan-wallet")
        scroll("Stop Renewing"); shot("account-plan-end")
        tap("Stop Renewing"); shot("account-plan-stop")
        compose.onAllNodesWithText("Stop Renewing").onLast().performClick(); settle()
        compose.onNodeWithText("Resume Renewal").assertExists()
    }
    @Test fun planChinese() { page(Look.Chinese, "plan-zh", "account/plan", "当前套餐") }
    @Test fun planDark() { page(Look.Dark, "plan-dark", "account/plan", "Current plan") }
    @Test fun planFailed() {
        demo.on("GET", "/api/user/membership") { throw java.io.IOException("off") }
        look(Look.Light); open("account/plan"); shot("account-plan-failed")
    }

    @Test fun pricing() {
        page(Look.Light, "pricing", "account/pricing", "Build more with D1V"); scroll("Privacy Policy"); shot("account-pricing-end")
        scroll("Yearly"); tap("Yearly"); scroll("Build more"); shot("account-pricing-yearly")
    }
    @Test fun pricingChinese() { page(Look.Chinese, "pricing-zh", "account/pricing", "用 D1V 构建更多") }
    @Test fun pricingDark() { page(Look.Dark, "pricing-dark", "account/pricing", "Build more with D1V") }
    @Test fun pricingSmall() { page(Look.Small, "pricing-ja", "account/pricing", "D1V でもっと作る") }
    @Test fun pricingTablet() { page(Look.Tablet, "pricing-tablet", "account/pricing", "Build more with D1V") }

    @Test fun usage() { page(Look.Light, "usage", "account/usage", "Cost by month"); tap("12 months"); shot("account-usage-12") }
    @Test fun usageSmall() { page(Look.Small, "usage-ja", "account/usage", "月ごとの費用") }
    @Test fun credits() { page(Look.Light, "credits", "account/credits", "Wallet top-up") }
    @Test fun creditsChinese() { page(Look.Chinese, "credits-zh", "account/credits", "钱包充值") }
    @Test fun orders() { page(Look.Light, "orders", "account/orders", "Build · Monthly") }
    @Test fun ordersChinese() { page(Look.Chinese, "orders-zh", "account/orders", "钱包充值") }
    @Test fun ordersEmpty() {
        demo.on("GET", "/api/package_order/my-orders") { "[]" }
        page(Look.Light, "orders-empty", "account/orders", "No Orders Yet")
    }

    @Test fun keys() {
        page(Look.Light, "keys", "account/keys", "MacBook CLI")
        compose.onNodeWithContentDescription("Create API Key").performClick(); settle(); shot("account-key-new")
        compose.onNodeWithContentDescription("Name").performTextInput("Deploy script"); settle(200)
        tap("Create"); shot("account-key-created")
        compose.onNodeWithText("Copy Key").performClick(); settle(); shot("account-key-copied")
        compose.onNodeWithText("Done").performClick(); settle()
        compose.onNodeWithText("Deploy script").assertExists()
        assertNothingMissing()
    }
    @Test fun keyDelete() {
        look(Look.Light); open("account/keys")
        compose.onAllNodesWithContentDescription("More").onFirst().performClick(); settle(); shot("account-key-menu")
        compose.onNodeWithText("Delete").performClick(); settle(); shot("account-key-delete")
        compose.onNodeWithText("Delete Key").performClick(); settle()
        compose.onNodeWithText("MacBook CLI").assertDoesNotExist()
        assertNothingMissing()
    }
    @Test fun keysChinese() { page(Look.Chinese, "keys-zh", "account/keys", "MacBook CLI") }
    @Test fun keysEmpty() { demo.on("GET", "/api/user/api-keys") { "[]" }; page(Look.Light, "keys-empty", "account/keys", "No API Keys") }
    @Test fun keysFailed() {
        demo.on("GET", "/api/user/api-keys") { throw java.io.IOException("off") }
        look(Look.Light); open("account/keys"); shot("account-keys-failed")
    }

    @Test fun github() {
        page(Look.Light, "github", "account/github", "@alex-dev")
        tap("Disconnect GitHub"); shot("account-github-ask")
        compose.onNodeWithText("Disconnect").performClick(); settle()
        compose.onNodeWithText("Connect GitHub").assertExists(); shot("account-github-off")
    }
    @Test fun githubChinese() { page(Look.Chinese, "github-zh", "account/github", "@alex-dev") }
    @Test fun invites() { page(Look.Light, "invites", "account/invites", "ALEX24") }
    @Test fun invitesChinese() { page(Look.Chinese, "invites-zh", "account/invites", "邀请码") }
    @Test fun invitesAccept() {
        demo.on("GET", "/api/user/info") { """{"id":1,"slug":"alex","invite_code":"ALEX24","referral_code":"-"}""" }
        demo.on("GET", "/api/user/invitations") { "[]" }
        look(Look.Light); open("account/invites"); shot("account-invites-new")
        tap("Have an invite code?"); shot("account-invite-accept")
    }

    @Test fun settings() { page(Look.Light, "settings", "account/settings", "Appearance") }
    @Test fun about() { page(Look.Light, "about", "account/about", "Version") }
    @Test fun aboutChinese() { page(Look.Chinese, "about-zh", "account/about", "版本") }
    @Test fun licences() { page(Look.Light, "licences", "account/licences", "OkHttp") }
}
