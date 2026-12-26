package ai.d1v.android.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DictationTest {
    private class Fake : SpeechEngine {
        lateinit var events: SpeechEvents
        var cancelled = 0
        override fun start(language: String, events: SpeechEvents) { this.events = events }
        override fun stop() {}
        override fun cancel() { cancelled++ }
    }
    private val engine = Fake()
    private var draft = ""
    private val failures = mutableListOf<SpeechFailure>()
    private val dictation = Dictation(engine, { draft }, { draft = it }, failures::add)

    @Test fun partialTextsReplaceEachOtherAfterWhatWasTyped() {
        draft = "Please"
        dictation.start("en-US")
        engine.events.heard("add a", false)
        engine.events.heard("add a button", true)
        assertEquals("Please add a button", draft)
        assertFalse(dictation.listening)
    }

    @Test fun typingOrSendingWhileListeningKeepsTheUsersText() {
        dictation.start("en-US")
        engine.events.heard("hello", false)
        draft = "" // sent
        engine.events.heard("hello there", true)
        assertEquals("", draft)
        assertFalse(dictation.listening)
        assertEquals(1, engine.cancelled)
    }

    @Test fun lateResultsOfACancelledUtteranceAreIgnored() {
        dictation.start("en-US")
        val old = engine.events
        dictation.cancel()
        dictation.start("en-US")
        old.heard("old", true)
        assertEquals("", draft)
        assertTrue(dictation.listening)
    }

    @Test fun silenceIsNotAnError() {
        dictation.start("en-US")
        engine.events.failed(SpeechFailure.Silence)
        dictation.start("en-US")
        engine.events.failed(SpeechFailure.Other)
        assertEquals(listOf(SpeechFailure.Other), failures)
    }

    @Test fun chineseAndJapaneseGetNoSpace() {
        assertEquals("帮我加一个按钮", Dictation.join("帮我", "加一个按钮"))
        assertEquals("Fix 这个", Dictation.join("Fix ", "这个"))
        assertEquals("say hi", Dictation.join("say", " hi "))
    }
}
