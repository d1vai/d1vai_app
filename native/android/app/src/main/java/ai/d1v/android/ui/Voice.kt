package ai.d1v.android.ui

import ai.d1v.android.R
import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import java.util.Locale

internal enum class SpeechFailure { Silence, Permission, Language, Other }

/** One utterance: partial texts, then either a final text or a failure. */
internal interface SpeechEvents {
    fun heard(text: String, done: Boolean)
    fun failed(failure: SpeechFailure)
}

internal interface SpeechEngine {
    fun start(language: String, events: SpeechEvents)
    /** Ends the utterance; the final text still arrives. */
    fun stop()
    fun cancel()
}

/** Null where the phone has no speech service. Tests and the demo can give their own. */
internal val LocalSpeech = staticCompositionLocalOf<((Context) -> SpeechEngine?)> {
    { context -> if (SpeechRecognizer.isRecognitionAvailable(context)) SystemSpeech(context.applicationContext) else null }
}

/**
 * Writes what is said after the text already in a draft. It gives up, leaving the draft alone,
 * as soon as anything else changes it: typing, or sending.
 */
@Stable internal class Dictation(private val engine: SpeechEngine, private val read: () -> String, private val write: (String) -> Unit,
    private val report: (SpeechFailure) -> Unit) {
    var listening by mutableStateOf(false); private set
    private var base = ""
    private var written = ""
    private var utterance = 0

    fun start(language: String) {
        if (listening) return
        base = read()
        written = base
        listening = true
        val mine = ++utterance
        engine.start(language, object : SpeechEvents {
            override fun heard(text: String, done: Boolean) {
                if (mine != utterance || !listening) return
                if (read() != written) return cancel()
                if (text.isNotBlank()) { written = join(base, text); write(written) }
                if (done) listening = false
            }
            override fun failed(failure: SpeechFailure) {
                if (mine != utterance || !listening) return
                listening = false
                if (failure != SpeechFailure.Silence) report(failure)
            }
        })
    }

    fun stop() { if (listening) engine.stop() }
    fun cancel() {
        utterance++
        listening = false
        engine.cancel()
    }

    companion object {
        /** A space between the old text and the new, except in scripts that do not use one. */
        fun join(before: String, spoken: String): String {
            val next = spoken.trim()
            if (before.isEmpty()) return next
            val spaced = !before.last().isWhitespace() && !unspaced(before.last()) && !unspaced(next.first())
            return if (spaced) "$before $next" else before + next
        }
        private fun unspaced(c: Char) = when (Character.UnicodeScript.of(c.code)) {
            Character.UnicodeScript.HAN, Character.UnicodeScript.HIRAGANA, Character.UnicodeScript.KATAKANA, Character.UnicodeScript.THAI -> true
            else -> c in "、。，！？：；"
        }
    }
}

/** The dictation of one draft, or null when the phone cannot listen. It stops when the composer leaves. */
@Composable internal fun rememberDictation(key: Any?, read: () -> String, write: (String) -> Unit): Dictation? {
    val context = LocalContext.current
    val shell = LocalShell.current
    val make = LocalSpeech.current
    val denied = stringResource(R.string.voice_denied)
    val unsupported = stringResource(R.string.voice_language)
    val failed = stringResource(R.string.voice_failed)
    val latestRead by rememberUpdatedState(read)
    val latestWrite by rememberUpdatedState(write)
    val dictation = remember(key, context, make) {
        make(context)?.let { engine ->
            Dictation(engine, { latestRead() }, { latestWrite(it) }) {
                shell.say(when (it) { SpeechFailure.Permission -> denied; SpeechFailure.Language -> unsupported; else -> failed })
            }
        }
    }
    DisposableEffect(dictation) { onDispose { dictation?.cancel() } }
    return dictation
}

/** Tap to speak, tap again when done. */
@Composable internal fun MicButton(dictation: Dictation, enabled: Boolean) {
    val context = LocalContext.current
    val shell = LocalShell.current
    val denied = stringResource(R.string.voice_denied)
    val language = Locale.getDefault().toLanguageTag()
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) dictation.start(language) else shell.say(denied)
    }
    LaunchedEffect(enabled) { if (!enabled) dictation.cancel() }
    val colors = MaterialTheme.colorScheme
    val listening = dictation.listening
    IconButton({
        when {
            listening -> dictation.stop()
            context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED -> dictation.start(language)
            else -> permission.launch(Manifest.permission.RECORD_AUDIO)
        }
    }, Modifier.size(48.dp), enabled = enabled) {
        Box(Modifier.size(34.dp).background(if (listening) colors.primary else androidx.compose.ui.graphics.Color.Transparent, CircleShape),
            contentAlignment = Alignment.Center) {
            Icon(Icons.Rounded.Mic, stringResource(if (listening) R.string.voice_stop else R.string.voice_start), Modifier.size(22.dp),
                tint = if (listening) colors.onPrimary else if (enabled) colors.primary else colors.outline)
        }
    }
}

/** The phone's own speech service. */
private class SystemSpeech(private val context: Context) : SpeechEngine {
    private var recognizer: SpeechRecognizer? = null

    override fun start(language: String, events: SpeechEvents) {
        cancel()
        try {
            val next = SpeechRecognizer.createSpeechRecognizer(context)
            recognizer = next
            next.setRecognitionListener(object : RecognitionListener {
                private fun text(results: Bundle?) = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull().orEmpty()
                override fun onPartialResults(partialResults: Bundle?) = events.heard(text(partialResults), false)
                override fun onResults(results: Bundle?) { events.heard(text(results), true); release() }
                override fun onError(error: Int) {
                    events.failed(when (error) {
                        SpeechRecognizer.ERROR_NO_MATCH, SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> SpeechFailure.Silence
                        SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> SpeechFailure.Permission
                        // ERROR_LANGUAGE_NOT_SUPPORTED and ERROR_LANGUAGE_UNAVAILABLE, API 31.
                        12, 13 -> SpeechFailure.Language
                        else -> SpeechFailure.Other
                    })
                    release()
                }
                override fun onReadyForSpeech(params: Bundle?) {}
                override fun onBeginningOfSpeech() {}
                override fun onRmsChanged(rmsdB: Float) {}
                override fun onBufferReceived(buffer: ByteArray?) {}
                override fun onEndOfSpeech() {}
                override fun onEvent(eventType: Int, params: Bundle?) {}
            })
            next.startListening(Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
                .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                .putExtra(RecognizerIntent.EXTRA_LANGUAGE, language)
                .putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true))
        } catch (_: RuntimeException) {
            release()
            events.failed(SpeechFailure.Other)
        }
    }

    override fun stop() { recognizer?.stopListening() }
    override fun cancel() { recognizer?.cancel(); release() }
    private fun release() { recognizer?.destroy(); recognizer = null }
}
