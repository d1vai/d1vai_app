package ai.d1v.android.ui

import ai.d1v.android.R
import ai.d1v.android.data.ApiFailure
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.junit.Assert.*
import org.junit.Test
import java.io.IOException

class AccountLogicTest {
    @Test fun aBusyActionDoesNotSendTwice() {
        val action = AccountAction(CoroutineScope(Dispatchers.Unconfined))
        val gate = CompletableDeferred<Unit>()
        var sent = 0
        action.run { sent++; gate.await() }
        action.run { sent++ }
        assertTrue(action.busy)
        assertEquals(1, sent)
        gate.complete(Unit)
        assertFalse(action.busy)
    }

    @Test fun aFailureKeepsTheServersWordsAndFreesTheButton() {
        val action = AccountAction(CoroutineScope(Dispatchers.Unconfined))
        action.run { throw ApiFailure(400, 400, "invalid or expired code") }
        assertEquals("invalid or expired code", action.problem?.text)
        assertFalse(action.busy)
        action.run { throw IOException("socket") }
        assertEquals(AccountProblem(R.string.ui_error_network), action.problem)
        assertNull(accountProblem(ApiFailure(500, null, "Request failed (HTTP 500)")).text)
        assertNull(accountProblem(ApiFailure(401, null, "token abc expired")).text)
    }

    @Test fun formRules() {
        assertTrue(emailLooksValid(" a@b.co "))
        assertFalse(emailLooksValid("a.b@c"))
        assertFalse(emailLooksValid("a b@c.de"))
        assertTrue(passwordValid("12345678", "12345678"))
        assertFalse(passwordValid("1234567", "1234567"))
        assertFalse(passwordValid("12345678", "12345679"))
        assertTrue(canDeleteAccount(true, "1234", " delete "))
        assertFalse(canDeleteAccount(false, "1234", "DELETE"))
        assertFalse(canDeleteAccount(true, "123", "DELETE"))
        assertFalse(canDeleteAccount(true, "1234", "DELET"))
    }
}
