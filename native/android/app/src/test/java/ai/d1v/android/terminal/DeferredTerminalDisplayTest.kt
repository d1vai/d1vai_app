package ai.d1v.android.terminal

import org.junit.Assert.*
import org.junit.Test

class DeferredTerminalDisplayTest {
    @Test fun browsingDoesNotAllocateAndReconnectReusesDisplay() {
        var allocations = 0
        val disposed = mutableListOf<Any>()
        val slot = DeferredTerminalDisplay({ allocations++; Any() }, { disposed.add(it) })

        // Merely entering / leaving the terminal route must not instantiate its WebView.
        assertNull(slot.current)
        assertNull(slot.values.value)
        slot.close()
        assertEquals(0, allocations)
        assertTrue(disposed.isEmpty())

        val first = slot.open()
        assertEquals(1, allocations)
        assertSame(first, slot.values.value)
        repeat(50) { assertSame(first, slot.open()) } // detach/reconnect retains VT scrollback
        assertEquals(1, allocations)

        slot.close()
        slot.close()
        assertNull(slot.current)
        assertEquals(listOf(first), disposed)
    }
}
