package ai.d1v.android.screens

import androidx.compose.ui.test.*
import ai.d1v.android.ui.ImportSheet
import ai.d1v.android.ui.PlanLimitContent
import ai.d1v.android.data.GitHubRepo
import ai.d1v.android.ui.relativeTime
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

class ProjectsShots : Shots() {
    private fun list(look: Look, name: String) { look(look); open(); shot(name); assertNothingMissing() }
    @Test fun light() = list(Look.Light, "projects")
    @Test fun dark() = list(Look.Dark, "projects-dark")
    @Test fun chinese() = list(Look.Chinese, "projects-zh")
    @Test fun small() = list(Look.Small, "projects-ja-small")
    @Test fun tablet() = list(Look.Tablet, "projects-tablet")

    @Test fun archivedAndMenu() {
        look(Look.Light); open()
        compose.onNode(hasScrollToNodeAction()).performScrollToNode(hasText("Archived (1)"))
        compose.onNodeWithText("Archived (1)").performClick(); settle()
        compose.onNode(hasScrollToNodeAction()).performScrollToNode(hasText("Launch Countdown")); settle()
        shot("projects-archived")
        compose.onNodeWithText("Launch Countdown").performTouchInput { longClick() }; settle()
        shot("projects-menu")
        compose.onNodeWithText("Delete Project").performClick(); settle()
        shot("projects-delete")
        compose.onNodeWithText("Delete Project").performClick(); settle(1200)
        compose.onNodeWithText("Launch Countdown").assertDoesNotExist()
        shot("projects-deleted")
        assertNothingMissing()
    }

    @Test fun swipe() {
        look(Look.Light); open()
        compose.onNodeWithText("Bloom Florist").performTouchInput { swipeLeft() }; settle()
        compose.onNodeWithText("Delete “Bloom Florist”?").assertExists()
    }

    @Test fun search() {
        look(Look.Light); open()
        compose.onNodeWithContentDescription("Search projects").performTextInput("offline"); settle()
        compose.onNodeWithText("Trailhead").assertExists(); compose.onNodeWithText("Ledgerly").assertDoesNotExist()
        shot("projects-search")
    }

    @Test fun empty() {
        demo.on("GET", "/api/projects") { "[]" }
        demo.on("GET", "/api/user/membership") { """{"plan":"free","limits":{"max_projects":10,"workspace_seconds_per_month":10800},"usage":{"projects":0,"workspace_seconds":0}}""" }
        look(Look.Light); open(); shot("projects-empty")
    }

    @Test fun failed() {
        demo.on("GET", "/api/projects") { "not json{" }
        look(Look.Light); open(); shot("projects-failed")
    }

    @Test fun atTheLimit() {
        demo.on("GET", "/api/user/membership") { """{"plan":"free","limits":{"max_projects":6,"workspace_seconds_per_month":10800},"usage":{"projects":6,"workspace_seconds":9500},"can_create_project":false}""" }
        look(Look.Light); open(); shot("projects-at-limit")
        compose.onNodeWithContentDescription("New project").performClick(); settle(1200)
        compose.onNodeWithText("View Plans").assertExists()
        shot("projects-limit-sheet")
    }

    @Test fun limitContent() { look(Look.Chinese); show { androidx.compose.material3.Surface { PlanLimitContent(true, {}, {}) } }; shot("projects-limit-hours-zh") }

    private fun new(look: Look, name: String) { look(look); open("projects/new"); shot(name); assertNothingMissing() }
    @Test fun newProject() = new(Look.Light, "new")
    @Test fun newProjectChinese() = new(Look.Chinese, "new-zh")
    @Test fun newProjectSmall() = new(Look.Small, "new-ja-small")
    @Test fun newProjectDark() = new(Look.Dark, "new-dark")
    @Test fun newProjectTablet() = new(Look.Tablet, "new-tablet")

    @Test fun templateChoiceKeepsTheText() {
        look(Look.Light); open("projects/new")
        compose.onNodeWithContentDescription("Project description").performTextInput("A booking page for my studio"); settle()
        compose.onNodeWithText("Template").performScrollTo().performClick(); settle(1000)
        compose.onNodeWithText("Storefront").performClick(); settle(1000)
        compose.onNodeWithText("A booking page for my studio").assertExists()
        compose.onNodeWithText("Storefront").assertExists()
        shot("new-with-template")
    }

    @Test fun creatingThenFailed() {
        val gate = CountDownLatch(1)
        demo.on("POST", "/api/projects/create-with-integrations") { gate.await(20, TimeUnit.SECONDS); "broken{" }
        look(Look.Light); open("projects/new")
        compose.onNodeWithContentDescription("Project description").performTextInput("A booking page for my studio"); settle()
        compose.onNodeWithText("Create").performClick(); settle()
        compose.onNodeWithText("Create").assertIsNotEnabled()
        shot("new-creating")
        gate.countDown(); settle(1200)
        compose.onNodeWithText("A booking page for my studio").assertExists()
        compose.onNodeWithText("Create").assertIsEnabled()
        shot("new-failed")
    }

    @Test fun createdOpensTheChat() {
        look(Look.Light); open("projects/new")
        compose.onNodeWithContentDescription("Project description").performTextInput("A booking page"); settle()
        compose.onNodeWithText("Create").performClick(); settle(1500)
        compose.onNodeWithText("Create").assertDoesNotExist()
    }

    private fun templates(look: Look, name: String) { look(look); open("projects/templates"); shot(name); assertNothingMissing() }
    @Test fun templatesLight() = templates(Look.Light, "templates")
    @Test fun templatesDark() = templates(Look.Dark, "templates-dark")
    @Test fun templatesSmall() = templates(Look.Small, "templates-ja-small")
    @Test fun templatesTablet() = templates(Look.Tablet, "templates-tablet")

    private fun github(look: Look, name: String) { look(look); open("projects/github"); shot(name); assertNothingMissing() }
    @Test fun githubLight() = github(Look.Light, "github")
    @Test fun githubChinese() = github(Look.Chinese, "github-zh")

    @Test fun githubNotConnected() {
        demo.on("GET", "/api/github-app/status") { """{"configured":true,"connected":false,"token_valid":false}""" }
        look(Look.Light); open("projects/github"); shot("github-connect")
        compose.onAllNodesWithText("Connect GitHub").assertCountEquals(2)
    }

    @Test fun githubImport() {
        look(Look.Light); open("projects/github")
        compose.onNodeWithText("recipe-box").performClick(); settle(1000)
        shot("github-sheet")
        compose.onNodeWithText("Import").performClick(); settle(2000)
        compose.onNodeWithText("Import Repository").assertDoesNotExist()
    }

    @Test fun importSheetDark() {
        look(Look.Dark)
        show(true) { androidx.compose.material3.Surface(color = androidx.compose.material3.MaterialTheme.colorScheme.background) {
            ImportSheet(GitHubRepo(1, "recipe-box", "avery-dev/recipe-box", "", "", true), true, null) {} } }
        shot("github-importing-dark")
    }

    @Test fun relativeTimesReadNaturally() {
        val now = 1_000_000_000_000L
        assertNull(relativeTime(now - 30_000, now, Locale.US))
        assertEquals("24 minutes ago", relativeTime(now - 24 * 60_000, now, Locale.US))
        assertEquals("yesterday", relativeTime(now - 26 * 3_600_000L, now, Locale.US))
        assertEquals("5小时前", relativeTime(now - 5 * 3_600_000L, now, Locale.SIMPLIFIED_CHINESE))
    }
}
