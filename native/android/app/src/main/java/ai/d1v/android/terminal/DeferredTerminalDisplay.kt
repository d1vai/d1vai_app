package ai.d1v.android.terminal

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow

/** One display per terminal destination. Call from the owner thread. No work until explicit open. */
internal class DeferredTerminalDisplay<T : Any>(
    private val create: () -> T,
    private val dispose: (T) -> Unit
) {
    private val state = MutableStateFlow<T?>(null)
    val values = state.asStateFlow()
    val current: T? get() = state.value
    fun open(): T = current ?: create().also { state.value = it }
    fun close() {
        val display = current ?: return
        state.value = null
        dispose(display)
    }
}
