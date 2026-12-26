package ai.d1v.android.screens

import androidx.compose.ui.test.*
import org.junit.Test

class CommunityShots : Shots() {
    private fun tap(text: String) { compose.onAllNodesWithText(text).onFirst().performClick(); settle() }
    private fun press(label: String) { compose.onNodeWithContentDescription(label).performClick(); settle() }
    private fun projects() {
        demo.on("GET", "/api/projects") {
            """[{"id":"demo-1","project_name":"Bloom Florist","project_description":"Online shop for a neighborhood florist with same-day delivery slots.","status":"active"},
               {"id":"demo-2","project_name":"Trailhead","project_description":"Hiking route planner with offline maps.","status":"active"},
               {"id":"demo-6","project_name":"Launch Countdown","project_description":"Waitlist page.","status":"archived"}]"""
        }
    }

    @Test fun posts() {
        look(Look.Light); open("community")
        compose.onNodeWithText("Bloom Florist").assertExists(); shot("community-posts")
        press("Sort"); shot("community-sort")
        assertNothingMissing()
    }
    @Test fun postsDark() { look(Look.Dark); open("community"); shot("community-posts-dark") }
    @Test fun postsChinese() { look(Look.Chinese); open("community"); shot("community-posts-zh") }
    @Test fun postsSmall() { look(Look.Small); open("community"); shot("community-posts-ja-small") }
    @Test fun postsTablet() { look(Look.Tablet); open("community"); shot("community-posts-tablet") }

    @Test fun sections() {
        look(Look.Light); open("community")
        tap("Components"); shot("community-components"); press("Category"); shot("community-category")
        tap("All Categories"); tap("Skills"); shot("community-skills")
        tap("My Posts"); shot("community-mine")
        compose.onNodeWithText("Trailhead").assertDoesNotExist()
        assertNothingMissing()
    }
    @Test fun sectionsChinese() {
        look(Look.Chinese); open("community")
        tap("组件"); shot("community-components-zh"); tap("技能"); shot("community-skills-zh")
    }
    @Test fun emptyAndSearch() {
        look(Look.Light); demo.on("GET", "/api/community/posts") { "[]" }; open("community")
        compose.onNodeWithText("No Posts Yet").assertExists(); shot("community-empty")
        tap("My Posts"); shot("community-mine-empty")
        tap("Posts"); compose.onNodeWithContentDescription("Search posts").performTextInput("zebra"); settle(1200); shot("community-no-results")
    }
    @Test fun loadFailed() {
        look(Look.Light); demo.on("GET", "/api/community/posts") { "\"not a list\"" }; open("community")
        compose.onNodeWithText("Couldn't load").assertExists(); shot("community-failed")
    }

    @Test fun post() {
        look(Look.Light); open("community/post", "bloom-florist")
        compose.onNodeWithText("Open Live App").assertExists(); shot("community-post")
        press("More options"); shot("community-post-menu")
        tap("Unpublish"); shot("community-post-unpublish")
        compose.onAllNodesWithText("Unpublish").onLast().performClick(); settle()
        compose.onNodeWithText("Only you can see this draft.").assertExists(); shot("community-post-draft")
        assertNothingMissing()
    }
    @Test fun postChinese() { look(Look.Chinese); open("community/post", "bloom-florist"); shot("community-post-zh") }
    @Test fun postSmall() { look(Look.Small); open("community/post", "bloom-florist"); shot("community-post-ja-small") }
    @Test fun postDark() { look(Look.Dark); open("community/post", "bloom-florist"); shot("community-post-dark") }
    @Test fun postTablet() { look(Look.Tablet); open("community/post", "trailhead"); shot("community-post-tablet") }
    @Test fun postFailed() { look(Look.Light); demo.on("GET", "/api/community/posts/{slug}") { "null" }; open("community/post", "gone"); shot("community-post-failed") }
    @Test fun preview() { look(Look.Light); open("community/preview", "bloom-florist"); shot("community-preview") }

    @Test fun component() { look(Look.Light); open("community/component", "c1"); shot("community-component"); assertNothingMissing() }
    @Test fun componentDarkSmall() { look(Look.Small); open("community/component", "c3"); shot("community-component-ja-small") }
    @Test fun skill() { look(Look.Light); open("community/skill", "410"); shot("community-skill"); assertNothingMissing() }
    @Test fun skillDark() { look(Look.Dark); open("community/skill", "409"); shot("community-skill-dark") }

    @Test fun user() { look(Look.Light); open("community/user", "mika"); shot("community-user"); assertNothingMissing() }
    @Test fun userChinese() { look(Look.Chinese); open("community/user", "mika"); shot("community-user-zh") }
    @Test fun userTablet() { look(Look.Tablet); open("community/user", "mika"); shot("community-user-tablet") }

    @Test fun publish() {
        look(Look.Light); projects(); open("community/publish", "")
        shot("community-publish")
        tap("Choose a Project"); shot("community-publish-projects")
        compose.onNodeWithText("Launch Countdown").assertDoesNotExist()
        compose.onNodeWithText("Trailhead").performClick(); settle(); shot("community-publish-filled")
        compose.onNodeWithText("Publish").performScrollTo().performClick(); settle(); shot("community-publish-confirm")
        assertNothingMissing()
    }
    @Test fun publishExisting() {
        look(Look.Chinese); projects(); open("community/publish", "demo-1"); shot("community-publish-zh")
        compose.onNodeWithText("发布").performScrollTo(); settle(); shot("community-publish-zh-bottom")
    }
    @Test fun publishDark() { look(Look.Dark); projects(); open("community/publish", "demo-1"); shot("community-publish-dark") }
}
