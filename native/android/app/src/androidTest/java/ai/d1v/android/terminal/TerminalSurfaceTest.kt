package ai.d1v.android.terminal

import android.view.KeyEvent
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import ai.d1v.android.MainActivity
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

/** This test opens only packaged local assets, with no authenticated cloud session. */
@RunWith(AndroidJUnit4::class)
class TerminalSurfaceTest {
    @Test fun assetRendersAnsiResizesAndForwardsUserInputOffline() {
        ActivityScenario.launch(MainActivity::class.java).use { activity ->
            lateinit var surface:TerminalSurface
            val sizes=LinkedBlockingQueue<Pair<Int,Int>>()
            val input=LinkedBlockingQueue<String>()
            try {
                activity.onActivity { a ->
                    surface=TerminalSurface(a)
                    surface.onResize={w,h->sizes.offer(w to h)}
                    surface.onInput={s->input.offer(s)}
                    a.setContentView(surface.view)
                    surface.output("\u001b[32mD1V offline shell\u001b[0m\r\n".toByteArray())
                }
                val size=sizes.poll(15,TimeUnit.SECONDS)
                assertTrue("Bundled renderer initialized",size!=null && size.first>1 && size.second>0)
                var display=""
                repeat(30) {
                    if(display!="true") {
                        val latch=CountDownLatch(1)
                        activity.onActivity {surface.view.evaluateJavascript(
                          "!!document.querySelector('.xterm-accessibility-tree')?.textContent.includes('D1V offline shell')"
                        ) { display=it;latch.countDown() } }
                        assertTrue(latch.await(2,TimeUnit.SECONDS));if(display!="true")Thread.sleep(100)
                    }
                }
                assertEquals("true",display)
                // Focusing is asynchronous: a key sent before the field has it is lost. Wait until both
                // the window and the terminal's field are focused.
                var focused = false
                for (attempt in 1..100) {
                    val latch = CountDownLatch(1)
                    activity.onActivity {
                        surface.view.requestFocus()
                        surface.view.evaluateJavascript("(() => { const field = document.querySelector('textarea.xterm-helper-textarea'); " +
                            "field.focus(); return document.activeElement === field })()") { result ->
                            focused = result == "true" && surface.view.hasWindowFocus()
                            latch.countDown()
                        }
                    }
                    assertTrue(latch.await(2, TimeUnit.SECONDS))
                    if (focused) break
                    Thread.sleep(100)
                }
                assertTrue("The terminal field has the keyboard focus", focused)
                InstrumentationRegistry.getInstrumentation().waitForIdleSync()
                InstrumentationRegistry.getInstrumentation().sendKeyDownUpSync(KeyEvent.KEYCODE_A)
                assertEquals("a",input.poll(10,TimeUnit.SECONDS))
            }finally {activity.onActivity { surface.close() }}
        }
    }
}
