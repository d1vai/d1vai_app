package ai.d1v.android.demo

/** The sign-in screen's requests: a verification code is sent, and the demo has no account to finish with. */
internal fun Demo.signInDemo() {
    on("POST", "/api/user/verify-code") { "null" }
}
