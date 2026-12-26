package ai.d1v.android.screens

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.*
import ai.d1v.android.data.*
import ai.d1v.android.ui.*
import java.io.ByteArrayOutputStream
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.flow.flow
import org.junit.Test

class ChatShots : Shots() {
    private fun chat(look: Look, id: String = "demo-1", name: String = "Bloom Florist") {
        demo.on("GET", "/api/projects/demo-1") { """{"id":"demo-1","project_name":"Bloom Florist","latest_dev_deployment_url":"bloom-preview.d1v.app"}""" }
        demo.on("GET", "/api/projects/demo-4") { """{"id":"demo-4","project_name":"Studio Notes"}""" }
        look(look); open("chat", id, name); settle()
    }
    private fun list() = compose.onNode(hasScrollToIndexAction())
    private fun toTop() { list().performTouchInput { swipeDown() }; settle(); list().performScrollToIndex(0); settle() }
    private fun tap(text: String) { compose.onAllNodesWithText(text, substring = true).onFirst().performClick(); settle() }

    @Test fun conversation() {
        chat(Look.Light); shot("chat")
        toTop(); shot("chat-top")
        tap("5 tool calls"); shot("chat-tools-open")
        tap("Ran npm run test"); list().performTouchInput { swipeUp(startY = bottom * 0.6f, endY = bottom * 0.4f) }; settle(); shot("chat-tool-detail")
        assertNothingMissing()
    }
    @Test fun chinese() { chat(Look.Chinese); shot("chat-zh"); toTop(); shot("chat-zh-top") }
    @Test fun dark() { chat(Look.Dark); shot("chat-dark"); toTop(); shot("chat-dark-top") }
    @Test fun small() {
        chat(Look.Small); shot("chat-small-ja"); toTop(); shot("chat-small-ja-top")
    }
    @Test fun smallEmpty() { chat(Look.Small, "demo-4", "Studio Notes"); shot("chat-empty-small-ja") }
    @Test fun tablet() { chat(Look.Tablet); shot("chat-tablet") }

    @Test fun empty() {
        chat(Look.Chinese, "demo-4", "Studio Notes"); shot("chat-empty-zh")
        compose.onNodeWithText("改进外观").performClick(); settle(); shot("chat-draft-zh")
        // The draft is kept per project; later tests start clean.
        compose.onNodeWithTag("composer").performTextClearance()
    }
    @Test fun emptyLight() { chat(Look.Light, "demo-4", "Studio Notes"); shot("chat-empty") }

    @Test fun models() {
        chat(Look.Light); tap("claude-sonnet-4.5"); shot("chat-models")
        compose.onNodeWithText("Free").assertExists()
    }
    @Test fun modelsDarkChinese() { chat(Look.Dark); tap("claude-sonnet-4.5"); shot("chat-models-dark") }

    @Test fun preview() {
        chat(Look.Light); compose.onNodeWithText("Preview").performClick(); settle(); shot("chat-preview")
        compose.onNodeWithContentDescription("More").performClick(); settle(); shot("chat-preview-menu")
    }
    @Test fun noPreview() {
        chat(Look.Light, "demo-4", "Studio Notes"); compose.onNodeWithText("Preview").performClick(); settle(); shot("chat-preview-none")
    }

    private fun direct(api: WorkspaceApi, project: String = "demo-1", images: List<ChatImage> = emptyList(), dark: Boolean = false) {
        val nav = Nav(emptyList(), Route("chat", project, "Bloom Florist"))
        val shell = Shell(api, nav, null, {}, "system", {}, {}, {}, {})
        val entry = nav.top
        if (images.isNotEmpty()) entry.kept["chat:$project"] = ChatHold(ChatController(api, project, entry.scope)).also { it.images.addAll(images) }
        show(dark) {
            CompositionLocalProvider(LocalShell provides shell, LocalEntry provides entry) {
                Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) { ChatRoutes(entry.route) }
            }
        }
        settle()
    }

    /** A run that streams a few frames and stays open. */
    private fun running(): WorkspaceApi {
        val client = demo.client()
        return object : WorkspaceApi by client, ImageUploadApi by client {
            var stopped = false
            override suspend fun activeSession(projectId: String) = if (stopped) null else Run("live")
            override suspend fun cancel(sessionId: String) { stopped = true }
            override fun chatFrames(run: Run) = flow {
                val stream = ChatWire.Stream("live")
                listOf(
                    """{"type":"assistant","message":{"role":"assistant","content":[{"type":"thinking","thinking":"Find the banner."}]}}""",
                    """{"type":"content_block_delta","delta":{"type":"text_delta","text":"I'll update the banner and run the build to make sure everything still compiles."}}""",
                    """{"type":"tool_start","tool_call_id":"t1","tool_name":"Edit","input":{"file_path":"app/components/Banner.tsx"}}""",
                    """{"type":"tool_end","tool_call_id":"t1","tool_name":"Edit","success":true}""",
                    """{"type":"tool_start","tool_call_id":"t2","tool_name":"Bash","input":{"command":"npm run build"}}""",
                ).forEach { raw -> stream.parse(raw)?.let { emit(it) } }
                awaitCancellation()
            }
        }
    }

    @Test fun whileRunning() {
        look(Look.Light); direct(running())
        compose.onNodeWithContentDescription("Stop generating").assertExists()
        shot("chat-running")
    }

    private fun queueShot(look: Look, name: String, first: String, second: String) {
        look(look); direct(running())
        listOf(first, second).forEach {
            compose.onNodeWithTag("composer").performTextInput(it)
            compose.onNode(hasContentDescription("Queue Message") or hasContentDescription("加入队列")).performClick(); settle()
        }
        shot(name)
    }
    @Test fun queued() = queueShot(Look.Light, "chat-queue", "Also add a gift note field to checkout.",
        "Then run the tests again and tell me if anything fails.")
    @Test fun queuedChinese() = queueShot(Look.Chinese, "chat-queue-zh", "结账页再加一个礼品卡片留言框。", "然后重新跑一遍测试。")

    @Test fun queuePaused() {
        look(Look.Light); direct(running())
        compose.onNodeWithTag("composer").performTextInput("Also add a gift note field to checkout.")
        compose.onNodeWithContentDescription("Queue Message").performClick(); settle()
        compose.onNodeWithContentDescription("Stop generating").performClick(); settle()
        compose.onNodeWithText("Send Now").assertExists()
        shot("chat-queue-paused")
    }

    private fun picture(color: Int): ChatImage {
        val bitmap = Bitmap.createBitmap(200, 160, Bitmap.Config.ARGB_8888)
        Canvas(bitmap).apply { drawColor(color); drawCircle(70f, 70f, 40f, Paint().apply { this.color = -1 }) }
        val out = ByteArrayOutputStream(); bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
        return ChatImage(out.toByteArray(), "image/png", "a.png")
    }

    @Test fun attachments() {
        look(Look.Light); direct(demo.client(), images = listOf(picture(0xFFD6336C.toInt()), picture(0xFF2F9E44.toInt())))
        compose.onNodeWithTag("composer").performTextInput("Match the header to these two screenshots.\nKeep the logo where it is, and make the spacing a bit tighter on phones.")
        settle(); shot("chat-attachments")
        compose.onNodeWithTag("composer").performTextClearance()
    }

    @Test fun sendRefusedForHours() {
        val client = demo.client()
        val api = object : WorkspaceApi by client {
            override suspend fun execute(projectId: String, prompt: String, sessionId: String?, model: String?, engine: String): Run =
                throw ApiFailure(403, 40302, "Workspace hours exhausted")
        }
        look(Look.Light); direct(api)
        compose.onNodeWithTag("composer").performTextInput("Add a gift note field")
        compose.onNodeWithContentDescription("Send").performClick(); settle()
        compose.onNodeWithText("Cloud Workspace Hours Used Up").assertExists()
        shot("chat-hours")
    }

    @Test fun connectionLost() {
        look(Look.Dark)
        val client = demo.client()
        val api = object : WorkspaceApi by client {
            override suspend fun activeSession(projectId: String) = Run("live")
            override fun chatFrames(run: Run) = flow<ChatRow> { throw java.io.IOException("gone") }
        }
        direct(api, dark = true); shot("chat-lost-dark")
    }

    @Test fun historyFailed() {
        val client = demo.client()
        val api = object : WorkspaceApi by client {
            override suspend fun history(projectId: String, before: ChatRow?): List<ChatRow> = throw ApiFailure(500, null, "boom")
        }
        look(Look.Light); direct(api); shot("chat-failed")
    }

    @Test fun loading() {
        val client = demo.client()
        val api = object : WorkspaceApi by client {
            override suspend fun history(projectId: String, before: ChatRow?): List<ChatRow> = awaitCancellation()
        }
        look(Look.Light); direct(api); shot("chat-loading")
    }
}
