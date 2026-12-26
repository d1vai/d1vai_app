package ai.d1v.android.ui

import ai.d1v.android.data.ApiFailure
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException

class SignInEmailTest {
    @Test fun addressNeedsOneAtAndADotInTheDomain() {
        assertTrue(isPlausibleEmail(" ada@example.com "))
        assertFalse(isPlausibleEmail("ada@example"))
        assertFalse(isPlausibleEmail("ada@example."))
        assertFalse(isPlausibleEmail("@example.com"))
        assertFalse(isPlausibleEmail("ada@@example.com"))
        assertFalse(isPlausibleEmail(""))
    }

    @Test fun codeNeedsFourCharactersAfterTrimming() {
        assertTrue(codeLooksComplete(" 1234 "))
        assertFalse(codeLooksComplete("123"))
        assertFalse(codeLooksComplete("   "))
    }

    @Test fun resendCountdownRoundsUpAndStopsAtZero() {
        val deadline = 60_000L
        assertEquals(60, resendSecondsLeft(deadline, 0L))
        assertEquals(1, resendSecondsLeft(deadline, 59_001L))
        assertEquals(1, resendSecondsLeft(deadline, 59_999L))
        assertEquals(0, resendSecondsLeft(deadline, 60_000L))
        assertEquals(0, resendSecondsLeft(deadline, 75_000L))
    }

    @Test fun serverReasonIsShownOnlyForRejectedRequests() {
        assertEquals("Invalid code", serverReason(ApiFailure(400, null, "Invalid code")))
        assertEquals("Too many attempts", serverReason(ApiFailure(422, null, " Too many attempts ")))
        assertNull(serverReason(ApiFailure(401, null, "Sign in to continue")))
        assertNull(serverReason(ApiFailure(429, null, "Slow down")))
        assertNull(serverReason(ApiFailure(500, null, "Internal")))
        assertNull(serverReason(ApiFailure(400, null, "  ")))
        assertNull(serverReason(IOException("offline")))
    }
}
