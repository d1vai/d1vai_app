package ai.d1v.android.terminal

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import okio.ByteString.Companion.toByteString

class TerminalWireTest {
    @Test fun opensAndResizesWithNativeProtocol() {
        val open=JSONObject(TerminalWire.size("open",80,24))
        assertEquals("open",open.getString("type")); assertEquals(1,open.getInt("version"))
        assertEquals("xterm-256color",open.getString("term"));assertEquals(24,open.getInt("rows"))
        assertEquals(120,JSONObject(TerminalWire.size("resize",120,30)).getInt("cols"))
        assertThrows(IllegalArgumentException::class.java) {TerminalWire.size("resize",0,30)}
    }
    @Test fun userInputIsSplitAndOutputHasADifferentChannel() {
        val raw=("ls\rα🐈".repeat(16385)).toByteArray(Charsets.UTF_8)
        val frames=TerminalWire.input(raw).toList()
        assertTrue(frames.size>1)
        assertTrue(frames.all {it[0].toInt()==0 && it.size<=65537})
        val decoded=frames.flatMap { it.substring(1).toByteArray().toList() }.toByteArray()
        assertArrayEquals(raw,decoded)
        assertArrayEquals(byteArrayOf(1,2),TerminalWire.output(byteArrayOf(1,1,2).toByteString()))
        assertThrows(IllegalArgumentException::class.java) {TerminalWire.output(byteArrayOf(0,1).toByteString())}
    }
    @Test fun refreshReplacesOldTicketAndOnlyAllowsSecureSockets() {
        val next=TerminalWire.ticketUrl("wss://example.invalid/term?ticket=old&ticket=used&mode=relay","fresh +")
        assertFalse(next.contains("old"));assertFalse(next.contains("used")); assertTrue(next.contains("fresh"))
        assertTrue(next.startsWith("wss://example.invalid/term?"))
        listOf("ws://example.invalid/","https://example.invalid/","wss://user@example.invalid/","wss://example.invalid/#leak").forEach {
            assertThrows(IllegalArgumentException::class.java) { TerminalWire.ticketUrl(it,"t") }
        }
    }
}
