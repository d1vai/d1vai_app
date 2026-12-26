package ai.d1v.android.screens

import android.content.Context
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.test.core.app.ApplicationProvider
import ai.d1v.android.demo.Demo
import ai.d1v.android.demo.DemoRoot
import ai.d1v.android.demo.signInDemo
import ai.d1v.android.ui.SignIn
import org.junit.Test

class SignInShots : Shots() {
    private fun openSignedOut() {
        ApplicationProvider.getApplicationContext<Context>().getSharedPreferences("d1v_appearance", 0).edit().clear().commit()
        val client = Demo.standard().apply { signInDemo() }.client(signedIn = false)
        compose.setContent { DemoRoot(client, null) }
        settle()
    }

    @Test fun signIn() { look(Look.Light); openSignedOut(); compose.onNodeWithText("Continue with D1V").assertExists(); shot("signin-light") }
    @Test fun signInDark() { look(Look.Dark); openSignedOut(); shot("signin-dark") }
    @Test fun signInChinese() { look(Look.Chinese); openSignedOut(); compose.onNodeWithText("通过 D1V 继续").assertExists(); shot("signin-chinese") }
    @Test fun signInSmall() { look(Look.Small); openSignedOut(); shot("signin-small") }
    @Test fun signInTablet() { look(Look.Tablet); openSignedOut(); shot("signin-tablet") }
    @Test fun signInWaiting() {
        look(Look.Light); openSignedOut()
        compose.onNodeWithText("Continue with D1V").performClick()
        settle()
        compose.onNodeWithText("Cancel").assertExists()
        shot("signin-waiting")
    }
    @Test fun signInCallbackFailed() {
        look(Look.Light)
        val client = Demo.standard().apply { signInDemo() }.client(signedIn = false)
        show { Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) { SignIn(client, {}, "callback", {}) } }
        compose.onNodeWithText("Sign-in did not finish. Try again.").assertExists()
        shot("signin-callback-failed")
    }
    @Test fun emailAddress() {
        look(Look.Light); openSignedOut()
        compose.onNodeWithText("Continue with email").performClick()
        settle()
        shot("signin-email-address")
    }
    @Test fun emailCode() {
        look(Look.Light); openSignedOut()
        compose.onNodeWithText("Continue with email").performClick()
        settle()
        compose.onNodeWithContentDescription("Email").performTextInput("ada@example.com")
        compose.onNodeWithText("Continue").performClick()
        settle()
        compose.onNodeWithText("Verification code").assertExists()
        shot("signin-email-code")
    }
    @Test fun emailPassword() {
        look(Look.Dark); openSignedOut()
        compose.onNodeWithText("Continue with email").performClick()
        settle()
        compose.onNodeWithText("Use a password instead").performClick()
        settle()
        shot("signin-email-password-dark")
    }
}
