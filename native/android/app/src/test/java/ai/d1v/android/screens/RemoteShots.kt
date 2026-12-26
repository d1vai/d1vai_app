package ai.d1v.android.screens

import ai.d1v.android.demo.DemoRemote
import ai.d1v.android.demo.DemoRoot
import ai.d1v.android.remote.Grant
import ai.d1v.android.remote.LocalRemoteBackend
import ai.d1v.android.ui.Route
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.*
import org.junit.Test

class RemoteShots : Shots() {
    private fun start(look: Look = Look.Light, remote: DemoRemote = DemoRemote()) {
        look(look)
        val client = demo.client(true)
        compose.setContent { CompositionLocalProvider(LocalRemoteBackend provides { remote }) { DemoRoot(client, Route("computers")) } }
        settle(900)
    }
    private fun tap(text: String, substring: Boolean = false) {
        compose.onAllNodesWithText(text, substring = substring).onFirst().performClick(); settle()
    }
    private fun icon(description: String) { compose.onAllNodesWithContentDescription(description).onFirst().performClick(); settle() }
    private fun chip(label: String) {
        compose.onAllNodes(SemanticsMatcher(label) { it.config.getOrNull(SemanticsActions.OnClick)?.label == label }).onFirst().performClick(); settle()
    }
    private fun session(title: String = "Apple Pay in checkout") { tap("MacBook Pro"); tap(title) }

    @Test fun computers() { start(); shot("remote-computers") }
    @Test fun computersDark() { start(Look.Dark); shot("remote-computers-dark") }
    @Test fun computersSmall() { start(Look.Small, DemoRemote(showsPaused = true)); shot("remote-computers-small") }
    @Test fun computersEmpty() { start(remote = DemoRemote(empty = true)); shot("remote-computers-empty") }
    @Test fun computersEmptySmall() { start(Look.Small, DemoRemote(empty = true)); shot("remote-computers-empty-small") }
    @Test fun computersFailed() { start(remote = DemoRemote(listFails = true)); shot("remote-computers-failed") }
    @Test fun offline() { start(); tap("Mac Studio"); shot("remote-offline") }
    @Test fun paused() { start(remote = DemoRemote(showsPaused = true)); tap("MacBook Air"); shot("remote-paused") }
    @Test fun pausedChinese() { start(Look.Chinese, DemoRemote(showsPaused = true)); tap("MacBook Air"); shot("remote-paused-zh") }
    @Test fun pairing() { start(remote = DemoRemote(holdsPairing = true)); tap("Mac mini"); shot("remote-pairing") }
    @Test fun pairingSmall() { start(Look.Small, DemoRemote(holdsPairing = true)); tap("Mac mini"); shot("remote-pairing-small") }
    @Test fun pairingFailed() { start(remote = DemoRemote(refusal = "declined")); tap("Mac mini"); shot("remote-pairing-failed") }

    @Test fun sessions() { start(); tap("MacBook Pro"); shot("remote-sessions") }
    @Test fun sessionsDark() { start(Look.Dark); tap("MacBook Pro"); shot("remote-sessions-dark") }
    @Test fun sessionsChinese() { start(Look.Chinese); tap("MacBook Pro"); shot("remote-sessions-zh") }
    @Test fun sessionsStopped() { start(remote = DemoRemote(refusal = "turned_off")); tap("MacBook Pro"); shot("remote-sessions-turned-off") }
    @Test fun reconnecting() { start(remote = DemoRemote(refusal = "network")); tap("MacBook Pro"); shot("remote-sessions-reconnecting") }
    @Test fun access() { start(); tap("MacBook Pro"); icon("Access"); shot("remote-access") }
    @Test fun newSession() { start(); tap("MacBook Pro"); icon("New Session"); shot("remote-new-session") }

    @Test fun approval() { start(); session(); shot("remote-approval") }
    @Test fun approvalFull() { start(remote = DemoRemote(Grant.FULL)); session(); shot("remote-approval-full"); tap("Always Allow"); shot("remote-always") }
    @Test fun approvalDark() { start(Look.Dark); session(); shot("remote-approval-dark") }
    @Test fun approvalChinese() { start(Look.Chinese); session(); shot("remote-approval-zh") }
    @Test fun approvalSmall() { start(Look.Small); tap("MacBook Pro"); tap("Apple Pay in checkout"); shot("remote-approval-small") }
    @Test fun plan() { start(); session("Map payment intents"); shot("remote-plan") }
    @Test fun planDark() { start(Look.Dark); session("Map payment intents"); shot("remote-plan-dark") }
    @Test fun planChinese() { start(Look.Chinese); session("Map payment intents"); shot("remote-plan-zh") }
    @Test fun planSmall() { start(Look.Small); session("Map payment intents"); shot("remote-plan-small") }
    @Test fun planViewOnly() { start(remote = DemoRemote(Grant.VIEW)); session("Map payment intents"); shot("remote-plan-view-only") }
    @Test fun diff() { start(); session(); tap("View Changes"); shot("remote-diff") }
    @Test fun question() { start(); session("Fix docs links"); shot("remote-question") }
    @Test fun steps() { start(); session("Fix docs links"); tap("Ran pnpm markdownlint", substring = true); shot("remote-steps-open") }
    @Test fun running() { start(); session("Speed up the release build"); shot("remote-running") }
    @Test fun emptyChat() { start(); session("Order emails in Spanish"); shot("remote-empty-chat") }
    @Test fun viewOnly() { start(remote = DemoRemote(Grant.VIEW)); session("Fix docs links"); shot("remote-view-only") }
    @Test fun models() { start(); session("Fix docs links"); chip("Model"); shot("remote-models") }
    @Test fun permissions() { start(); session("Fix docs links"); chip("Permission Mode"); shot("remote-permissions") }
    @Test fun commands() { start(); session("Fix docs links"); compose.onNodeWithContentDescription("Message").performTextInput("/"); settle(); shot("remote-commands") }
    @Test fun tablet() { start(Look.Tablet); shot("remote-tablet-computers"); tap("MacBook Pro"); shot("remote-tablet-sessions"); tap("Apple Pay in checkout"); shot("remote-tablet") }
}
