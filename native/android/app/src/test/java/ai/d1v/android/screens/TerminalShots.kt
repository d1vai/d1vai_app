package ai.d1v.android.screens

import android.content.Context
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.test.core.app.ApplicationProvider
import ai.d1v.android.demo.Demo
import ai.d1v.android.demo.DemoRoot
import ai.d1v.android.demo.terminalDemo
import ai.d1v.android.terminal.ShellState
import ai.d1v.android.terminal.StickyControl
import ai.d1v.android.terminal.TerminalLiveView
import ai.d1v.android.terminal.TerminalQuotaState
import ai.d1v.android.terminal.TerminalStartState
import ai.d1v.android.ui.Route
import org.junit.Test

class TerminalShots : Shots() {
    private fun openTerminal(route: Route? = Route("terminal")) {
        ApplicationProvider.getApplicationContext<Context>().getSharedPreferences("d1v_appearance", 0).edit().clear().commit()
        val client = Demo.standard().apply { terminalDemo() }.client(signedIn = true)
        compose.setContent { DemoRoot(client, route) }
        settle()
    }

    /** A full-height page in the theme, for the pieces that are drawn without the workspace around them. */
    private fun page(dark: Boolean = false, content: @Composable () -> Unit) =
        show(dark) { Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) { content() } }

    @Test fun picker() { look(Look.Light); openTerminal(); compose.onNodeWithText("Bloom Florist").assertExists(); shot("terminal-picker") }
    @Test fun pickerDark() { look(Look.Dark); openTerminal(); shot("terminal-picker-dark") }
    @Test fun pickerChinese() { look(Look.Chinese); openTerminal(); compose.onNodeWithText("云工作区").assertExists(); shot("terminal-picker-chinese") }
    @Test fun pickerSmall() { look(Look.Small); openTerminal(); shot("terminal-picker-small") }
    @Test fun pickerTablet() { look(Look.Tablet); openTerminal(); shot("terminal-picker-tablet") }
    @Test fun start() {
        look(Look.Light); openTerminal()
        compose.onNodeWithText("Bloom Florist").performClick()
        settle()
        compose.onNodeWithText("Open terminal").assertExists()
        shot("terminal-start")
    }
    @Test fun quota() { look(Look.Light); page { TerminalQuotaState {} }; compose.onNodeWithText("View plans").assertExists(); shot("terminal-quota") }
    @Test fun quotaChinese() { look(Look.Chinese); page { TerminalQuotaState {} }; shot("terminal-quota-chinese") }
    @Test fun detachedStart() { look(Look.Dark); page(true) { TerminalStartState("Bloom Florist", ShellState.Detached) {} }; shot("terminal-detached-dark") }
    @Test fun liveReady() {
        look(Look.Light)
        page { TerminalLiveView(ShellState.Ready, "/workspace/demo-1", null, StickyControl(), {}, {}, {}, {}, {}, {}) }
        shot("terminal-live-light")
    }
    @Test fun liveReadySmall() {
        look(Look.Small)
        page { TerminalLiveView(ShellState.Ready, "/workspace/demo-1", null, StickyControl(), {}, {}, {}, {}, {}, {}) }
        shot("terminal-live-small")
    }
    @Test fun liveLost() {
        look(Look.Dark)
        page(true) { TerminalLiveView(ShellState.Lost, "/workspace/demo-1", null, StickyControl(), {}, {}, {}, {}, {}, {}) }
        shot("terminal-lost-dark")
    }
}
