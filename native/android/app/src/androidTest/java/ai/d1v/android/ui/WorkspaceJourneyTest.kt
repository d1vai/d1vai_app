package ai.d1v.android.ui

import androidx.compose.material3.*
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import ai.d1v.android.R
import ai.d1v.android.data.*
import kotlinx.coroutines.flow.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** Exercise the same WorkspaceRoot as MainActivity. No login, notification, network or real host. */
@RunWith(AndroidJUnit4::class)
class WorkspaceJourneyTest {
    @get:Rule val compose=createComposeRule()
    private fun label(id:Int)=InstrumentationRegistry.getInstrumentation().targetContext.getString(id)
    private class Fixture:WorkspaceApi {
        val submissions=mutableListOf<Pair<String,String?>>()
        override fun hasToken()=true
        override fun signOut()=error("unexpected")
        override fun beginBrowserLogin()=error("unexpected")
        override suspend fun completeBrowserLogin(callback:String)=error("unexpected")
        override suspend fun requestCode(email:String)=error("unexpected")
        override suspend fun loginPassword(email:String,password:String)=error("unexpected")
        override suspend fun loginCode(email:String,code:String)=error("unexpected")
        override suspend fun me()=Account("1","Fixture","user@example.invalid")
        override suspend fun membership()="Free"
        override suspend fun organizations()=emptyList<Organization>()
        override suspend fun projects(organizationId:String?)=listOf(Project("abc","Violet project","Fixture A","active"),Project("def","Amber project","Fixture B","active"))
        override suspend fun createProject(name:String,prompt:String,organizationId:String?)=error("unexpected")
        override suspend fun files(projectId:String)=listOf("README.md")
        override suspend fun file(projectId:String,path:String)="Repository ${projectId}"
        override suspend fun models()=listOf("fixture")
        override suspend fun history(projectId:String,before:ChatRow?)=listOf(ChatRow("h","assistant","History for $projectId","2026","run-$projectId"))
        override suspend fun activeSession(projectId:String):Run?=null
        override suspend fun execute(projectId:String,prompt:String,sessionId:String?,model:String?,engine:String):Run {
            submissions.add(projectId to sessionId);return Run("run-$projectId")
        }
        override suspend fun cancel(sessionId:String)=Unit
        override fun chatFrames(run:Run)=flowOf(ChatRow("a","assistant","Fixture response",terminal=true))
    }
    @Test fun navigateSendSwitchProjectAndOpenRemote() {
        val repo=Fixture()
        compose.setContent { WorkspaceRoot(repo,openBrowser={error("unexpected browser")},terminal={ Text("Fake terminal") }) { back ->
            Button(onClick=back){Text("Return from fixture computer")}
        } }
        compose.onNodeWithText("Violet project").performClick()
        compose.onNodeWithText(label(R.string.ui_start_chat)).performClick()
        compose.onNodeWithText("History for abc").assertIsDisplayed()
        compose.onNodeWithTag("composer").performTextInput("Question")
        compose.onNodeWithText(label(R.string.ui_send)).performClick()
        compose.onNodeWithText("Fixture response").assertIsDisplayed()
        compose.runOnIdle { check(repo.submissions==listOf("abc" to "run-abc")) }
        compose.onNodeWithText(label(R.string.ui_back)).performClick()
        compose.onNodeWithText(label(R.string.ui_back)).performClick()
        compose.onNodeWithText("Amber project").performClick()
        compose.onNodeWithText(label(R.string.ui_start_chat)).performClick()
        compose.onNodeWithText("History for def").assertIsDisplayed()
        compose.onNodeWithText("Fixture response").assertDoesNotExist()
        compose.onNodeWithText(label(R.string.ui_back)).performClick()
        compose.onNodeWithText(label(R.string.ui_back)).performClick()
        compose.onNodeWithText(label(R.string.ui_computers)).performClick()
        compose.onNodeWithText("Return from fixture computer").performClick()
        compose.onNodeWithText("Amber project").assertIsDisplayed()
    }
}
