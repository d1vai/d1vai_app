package ai.d1v.android.terminal

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class TerminalKeysTest {
    @Test fun ctrlLettersAreControlBytes() {
        assertEquals("\u0003", controlCode("c"))
        assertEquals("\u0003", controlCode("C"))
        assertEquals("\u0001", controlCode("a"))
        assertEquals("\u001a", controlCode("z"))
    }

    @Test fun ctrlPunctuationMatchesTheKeyboardConvention() {
        assertEquals("\u0000", controlCode("@"))
        assertEquals("\u001b", controlCode("["))
        assertEquals("\u001c", controlCode("\\"))
        assertEquals("\u001d", controlCode("]"))
        assertEquals("\u001e", controlCode("^"))
        assertEquals("\u001f", controlCode("_"))
        assertEquals("\u007f", controlCode("?"))
    }

    @Test fun otherTextPassesThroughUnchanged() {
        assertEquals("1", controlCode("1"))
        assertEquals("ls -la", controlCode("ls -la"))
        assertEquals("", controlCode(""))
        assertEquals("\u001b[A", controlCode("\u001b[A"))
    }

    @Test fun stickyControlAppliesToOneKeyOnly() {
        val sticky = StickyControl()
        assertEquals("c", sticky.apply("c"))
        sticky.toggle()
        assertTrue(sticky.armed)
        assertEquals("\u0003", sticky.apply("c"))
        assertFalse(sticky.armed)
        assertEquals("d", sticky.apply("d"))
    }

    @Test fun stickyControlDoesNotRewritePastedText() {
        val sticky = StickyControl()
        sticky.toggle()
        assertEquals("git status", sticky.apply("git status"))
        assertFalse(sticky.armed)
    }
}
