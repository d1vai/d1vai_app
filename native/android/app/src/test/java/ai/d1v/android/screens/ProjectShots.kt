package ai.d1v.android.screens

import androidx.compose.ui.test.*
import java.time.Duration
import org.junit.Test

class ProjectShots : Shots() {
    private fun overview(id: String = "demo-1") = open("project", id, "Bloom Florist")
    private fun tap(text: String, index: Int = 0) { compose.onAllNodesWithText(text)[index].performScrollTo().performClick(); settle() }
    private fun press(text: String, index: Int = 0) { compose.onAllNodesWithText(text)[index].performClick(); settle() }
    private fun icon(label: String, index: Int = 0) { compose.onAllNodesWithContentDescription(label)[index].performClick(); settle() }
    private fun scrollTo(text: String) { compose.onAllNodesWithText(text).onLast().performScrollTo(); settle() }
    private fun advance(seconds: Long) { repeat(seconds.toInt()) { org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idleFor(Duration.ofSeconds(1)); settle(120) } }

    @Test fun overviewLight() { look(Look.Light); overview(); shot("project-overview"); scrollTo("Project settings"); shot("project-overview-end"); assertNothingMissing() }
    @Test fun overviewDark() { look(Look.Dark); overview(); shot("project-overview-dark") }
    @Test fun overviewChinese() { look(Look.Chinese); overview(); shot("project-overview-zh") }
    @Test fun overviewSmall() { look(Look.Small); overview(); shot("project-overview-ja-small") }
    @Test fun overviewTablet() { look(Look.Tablet); overview(); shot("project-overview-tablet") }
    @Test fun overviewNew() { look(Look.Light); open("project", "demo-4", "Studio Notes"); shot("project-overview-new") }
    @Test fun overviewFailed() { look(Look.Light); open("project", "broken", "Broken"); shot("project-overview-failed") }
    @Test fun overviewMenu() { look(Look.Light); overview(); icon("More"); shot("project-menu") }

    @Test fun preview() {
        look(Look.Light); overview()
        press("Deploy preview"); advance(8); shot("project-preview-running")
        advance(12); advance(12); shot("project-preview-ready")
        assertNothingMissing()
    }

    @Test fun settings() {
        look(Look.Light); open("project/settings", "demo-1"); shot("project-settings")
        scrollTo("Delete project…"); shot("project-settings-end")
        tap("Delete project…"); shot("project-delete")
        assertNothingMissing()
    }
    @Test fun transfer() {
        look(Look.Light); open("project/settings", "demo-1")
        tap("Transfer project…"); shot("project-transfer")
        compose.onNodeWithContentDescription("New owner's email").performTextInput("sam@example.com"); settle()
        press("Transfer"); shot("project-transfer-confirm")
        press("Send request"); assertNothingMissing()
    }
    @Test fun settingsChinese() { look(Look.Chinese); open("project/settings", "demo-1"); shot("project-settings-zh") }

    @Test fun deployments() {
        look(Look.Light); open("project/deployments", "demo-1"); shot("project-deployments")
        press("Try new bundle splitting config"); advance(2); shot("project-log")
        assertNothingMissing()
    }
    @Test fun deploymentsDark() { look(Look.Dark); open("project/deployments", "demo-1"); shot("project-deployments-dark"); press("Show same-day delivery slots on product page"); shot("project-log-dark") }
    @Test fun deploymentsMenu() { look(Look.Light); open("project/deployments", "demo-1"); icon("Deploy"); shot("project-deploy-menu") }
    @Test fun deploymentsEmpty() { look(Look.Chinese); open("project/deployments", "demo-4"); shot("project-deployments-empty-zh") }

    @Test fun release() {
        look(Look.Light); overview("demo-2")
        press("Release"); advance(2); shot("project-release-checks")
        compose.onAllNodes(isToggleable()).onLast().performScrollTo().performClick(); settle()
        compose.onAllNodesWithContentDescription("Production value").let { fields ->
            repeat(fields.fetchSemanticsNodes().size) { fields[it].performScrollTo().performTextInput("value-$it") }
        }
        settle(); shot("project-release-ready")
        press("Release", 1); compose.onNodeWithText("Release “Trailhead” to production?").assertExists()
        press("Release", 2); advance(8); shot("project-release-running")
        advance(30); shot("project-release-done")
        assertNothingMissing()
    }
    @Test fun releaseFails() {
        look(Look.Light); open("project", "demo-3", "Ledgerly")
        press("Release"); advance(2)
        compose.onAllNodes(isToggleable()).onLast().performScrollTo().performClick(); settle()
        compose.onAllNodesWithContentDescription("Production value").let { fields ->
            repeat(fields.fetchSemanticsNodes().size) { fields[it].performScrollTo().performTextInput("value-$it") }
        }
        settle(); press("Release", 1); press("Release", 2); advance(12); shot("project-release-failed")
        press("Try again"); advance(30)
        compose.onNodeWithText("Your project is live").assertExists()
        assertNothingMissing()
    }
    @Test fun releaseChinese() { look(Look.Chinese); overview(); press("发布"); advance(2); shot("project-release-zh") }

    @Test fun domains() {
        look(Look.Light); open("project/domains", "demo-1"); shot("project-domains")
        icon("Add domain"); shot("project-domain-add")
        compose.onNodeWithContentDescription("Domain").performTextInput("not a domain"); settle()
        press("Add"); shot("project-domain-invalid")
        assertNothingMissing()
    }
    @Test fun domainsEmpty() { look(Look.Dark); open("project/domains", "demo-2"); shot("project-domains-empty-dark") }
    @Test fun domainsSmall() { look(Look.Small); open("project/domains", "demo-1"); shot("project-domains-ja-small") }
    @Test fun domainRemove() { look(Look.Chinese); open("project/domains", "demo-1"); icon("更多", 1); shot("project-domain-menu-zh"); press("移除…"); shot("project-domain-remove-zh") }

    @Test fun env() {
        look(Look.Light); open("project/env", "demo-1"); shot("project-env")
        press("STRIPE_SECRET_KEY"); advance(1); shot("project-env-revealed")
        assertNothingMissing()
    }
    @Test fun envEdit() {
        look(Look.Light); open("project/env", "demo-1")
        icon("More", 2); shot("project-env-menu")
        press("Edit…"); advance(1); shot("project-env-edit")
        assertNothingMissing()
    }
    @Test fun envAdd() { look(Look.Dark); open("project/env", "demo-1"); icon("Add variable"); shot("project-env-add-dark") }
    @Test fun envImport() {
        look(Look.Light); open("project/env", "demo-1")
        icon("More"); press("Import .env…")
        compose.onNodeWithContentDescription("Contents of a .env file").performTextInput("# Payments\nSTRIPE_SECRET_KEY=sk_demo_value\nexport RESEND_API_KEY=\"re_9xYz\"\nPUBLIC_SITE_URL=https://bloomflorist.example.com\n")
        settle(); shot("project-env-import")
        press("Import"); assertNothingMissing()
    }
    @Test fun envExport() { look(Look.Light); open("project/env", "demo-1"); icon("More"); press("Export development .env…"); advance(1); shot("project-env-export") }
    @Test fun envSmall() { look(Look.Small); open("project/env", "demo-1"); shot("project-env-ja-small") }
    @Test fun envEmpty() { look(Look.Light); open("project/env", "demo-4"); shot("project-env-empty") }
    @Test fun envTablet() { look(Look.Tablet); open("project/env", "demo-1"); shot("project-env-tablet") }
}
