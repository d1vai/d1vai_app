package ai.d1v.android.remote

import org.junit.Test
import org.junit.Assert.*

class RemoteUxTest {
    @Test fun simulatedTokenBurstPublishesExactTailWithBoundedUpdates() {
        val stream = LiveTextBuffer(limit = 64_000)
        var expected = ""
        var publications = 0
        var final = ""
        repeat(12_000) { step ->
            val token = "%05d:token;".format(step)
            expected = (expected + token).takeLast(64_000)
            stream.append(token)
            val now = step.toLong()
            if (stream.remaining(now) == 0L) {
                final = stream.publish(now)
                publications++
                assertEquals(expected, final)
            }
        }
        // Trailing timer publishes the last chunk, even without another stream.delta.
        final = stream.publish(12_033)
        publications++
        assertEquals(expected, final)
        assertEquals(365, publications)
        assertTrue(publications * 30 < 12_000)
        assertEquals(12_000, stream.revision)
        val revision = stream.revision
        stream.replace("new session")
        assertTrue(stream.revision > revision)
        assertEquals(0L, stream.remaining(12_034))
        assertEquals("new session", stream.publish(12_034))
        stream.append("a".repeat(100_000))
        assertEquals("a".repeat(64_000), stream.publish(12_067))
    }

    @Test fun scrollAnchorUsesSequenceRatherThanIndexAcrossStreamingUpdates() {
        val rows = (10L..14L).map { Entry(it, "Assistant", "$it") }
        val old = ScrollAnchor(12L, 48, newest = false)
        assertEquals(2 to 48, scrollIndex(old, rows, live = false))
        assertEquals(3 to 48, scrollIndex(old, rows, live = true))
        assertEquals(4 to 48, scrollIndex(old, rows + Entry(15, "Message", "new"), live = true))
        assertNull(scrollIndex(old, rows.drop(3), live = false))
        assertEquals(0 to 0, scrollIndex(ScrollAnchor(10L, 50, newest = true), rows, live = true))
    }

    @Test fun timelineCapsHistoryWithoutReorderingOrRevivingResolvedApprovals() {
        var timeline = Timeline()
        (1L..2_005L).forEach { seq ->
            timeline = timeline.append("s", obj("session_id" to "s", "seq" to seq, "type" to "message", "text" to "fixture $seq"))
        }
        assertEquals(2_000, timeline.rows.size)
        assertEquals((6L..2_005L).toList(), timeline.rows.keys.toList())
        val same = timeline.append("s", obj("session_id" to "s", "seq" to 2_005L, "type" to "message", "text" to "duplicate"))
        assertSame(timeline, same)
    }
}
