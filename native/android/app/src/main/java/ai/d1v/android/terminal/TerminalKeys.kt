package ai.d1v.android.terminal

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue

/** The control byte that Ctrl produces with a typed character; other text passes through unchanged. */
internal fun controlCode(text: String): String {
    if (text.length != 1) return text
    return when (val c = text[0]) {
        in 'a'..'z' -> (c.code - 96).toChar().toString()
        in 'A'..'Z' -> (c.code - 64).toChar().toString()
        '@', ' ' -> "\u0000"
        '[' -> "\u001b"
        '\\' -> "\u001c"
        ']' -> "\u001d"
        '^' -> "\u001e"
        '_' -> "\u001f"
        '?' -> "\u007f"
        else -> text
    }
}

/** Ctrl as a sticky key: one tap arms it for the next key, which releases it. */
internal class StickyControl {
    var armed by mutableStateOf(false)
        private set

    fun toggle() { armed = !armed }

    fun apply(text: String): String {
        if (!armed) return text
        armed = false
        return controlCode(text)
    }
}

/** The keys a touch keyboard lacks, in the order of the iPhone key bar. */
internal object TerminalKeys {
    const val ESC = "\u001b"
    const val TAB = "\t"
    const val CTRL_C = "\u0003"
    const val UP = "\u001b[A"
    const val DOWN = "\u001b[B"
    const val RIGHT = "\u001b[C"
    const val LEFT = "\u001b[D"
    val symbols = listOf("|", "/", "~", "-", "_", "\$", "&", "*", ":", ";", "\"", "'", "<", ">", "{", "}", "[", "]", "\\", "`")
}
