# D1V for Android (native)

A Kotlin / Jetpack Compose client for D1V cloud projects and coding sessions on a paired computer. The Android app **does not run a local agent** and does not offer screen sharing or unrestricted remote desktop. A connected computer runs its own daemon and retains final authority over actions. No Flutter SDK, Dart runtime, Android NDK, production key, or account is required to build.

For the native interaction and performance review, see [UX and performance](UX-PERFORMANCE.md), including the reproducible stream fixture and synthetic device evidence.

## Local development

1. Install a JDK 17, Android SDK command-line tools and Android Studio (optional). Set `JAVA_HOME` and `ANDROID_HOME` to these installations. In Android Studio open **this directory**, not `flutter/android`.
2. Review and accept the SDK licenses, then install the dependencies:

   ```sh
   sdkmanager --licenses
   sdkmanager 'platforms;android-35' 'build-tools;34.0.0' 'platform-tools'
   cd native/android    # from the repository root
   ./gradlew :app:testDebugUnitTest :app:lintDebug :app:assembleDebug
   ```

   On Windows use `gradlew.bat`. The wrapper pins Gradle 8.9 and verifies the distribution SHA-256; the app pins AGP 8.7.3 and Kotlin/Compose compiler 2.0.21. On first use Gradle downloads its pinned dependencies. Neither the SDK directory nor `local.properties` belongs in Git. Debug APK: `app/build/outputs/apk/debug/app-debug.apk`.
3. For device tests, create an API 35 emulator (Android Studio Device Manager) or attach a **disposable** Android 8.0+ device with USB debugging. Wait for Android to finish booting, select that single test device, then run:

   ```sh
   adb devices
   ./gradlew :app:connectedDebugAndroidTest
   ```

   Debug and release share the existing application ID, so installing the debug build over a production-signed install will be rejected. Do **not** uninstall a real user's app to get around the signature check. Use a separate emulator. Fixtures do not need a D1V token, a real pairing or a live project.

## Interaction and trust boundaries

- Cloud login supports the browser handoff at `d1vai://login` (cold or warm launch) and email sign-in. The app verifies a pending, expiring state and exchanges a one-time code with its PKCE verifier. An arbitrary deep link is not evidence of login.
- Cloud and paired-computer sessions are separate. Open **Computers** to discover hosts for the signed-in account. Both ends must show the same pairing code; approve it on the computer only after comparing. New connections verify the pinned host identity. A relay is transport, not permission to control the computer.
- View-only access is not chat control. The host grant limits which actions can be requested. Owners review pending tool approvals in the active session. Losing access, host key mismatch or a locked key does not downgrade to plaintext. Neither passwords, authorization links nor pairing secrets belong in logs or issue reports.
- Android Keystore protects local credentials; Android backup is disabled. The `ai.d1v.d1vaiapp` application ID, launcher icon and `d1vai://login` callback match the released client. Legacy Flutter credentials are imported only from the application's private login preferences on signed in-place upgrades; signing out and back in is the fallback.
- The cloud data layer uses the production Apple/Flutter wire contracts, not a mock backend in production code. Admin pages that still use the official web dashboard open in the system browser without placing Android credentials in the URL; separate web sign-in can be required.

## Migration coverage

| Area | Native review build | Boundaries |
| --- | --- | --- |
| Access and projects | Browser/OTP/password login, organization context, project list/create/switch and project files | Reauthenticate if migration is unavailable. Advanced onboarding, invitations and GitHub import still require the existing workflow. |
| Cloud coding | History, sending, streamed replies, model/engine context and cancellation | Account/project changes invalidate stale updates. No Android-local agent. |
| Remote computer | Discovery and host-side confirmation, encrypted connection, inspect/create/select sessions, transcripts, per-session drafts, model and permission selection, prompts, stop and approvals | The desktop's current grant is the ceiling. A live paired turn and revoke/reconnect still need a test account and willing host. No remote display or screen-input service. |
| Terminal | Native project/controller/lifecycle and keyboard controls; VT rendering only uses bundled xterm in an isolated local WebView | This is the existing account-scoped cloud project shell, not shell access to the phone or an unpaired host. No external CDN. |
| Project dashboard | Read-only deployment, domain, commit, database-schema, storage, active-visitor and payment summaries | The web dashboard remains the authority for changes including deployment mutations, domain configuration, row editing, uploads, billing and secret management. |
| Community and account | Native browsing/search and detail, account information, membership and appearance | Publishing, checkout, advanced security and organization administration are not reimplemented by this preview. |
| Device/locale | Android 8.0+ (API 26), Material 3 phone/tablet layouts and accessibility semantics; English, Simplified Chinese and Japanese | This is **not** blanket parity with all 35 legacy Flutter localization files or every legacy route. Devices below API 26 should keep their current client. |

## Source map

| Directory | Responsibility |
| --- | --- |
| `app/src/main/java/ai/d1v/android/data` | Account-scoped cloud HTTPS/WebSocket calls, PKCE, storage, model and project context |
| `…/ui` | Phone/tablet navigation, projects, chat, files and account |
| `…/remote` | Relay subscription, host trust, pairing, lifecycle, remote daemon session RPCs and UI |
| `…/remote/crypto` | Wire-compatible adapter around the Noise protocol library; interoperability checks use Apple/daemon fixtures |
| `app/src/test`, `app/src/androidTest` | Offline JVM protocol tests and on-device UI/entry-point tests |

Reference: `apple/D1V` and `apple/D1VTests` (especially `RemoteComputersTests`, `RemoteTransportTests` and `remote-vectors.json`); `flutter/lib` is the existing Android migration baseline.

## Release boundary

The existing Flutter APK workflow and the download link are **unchanged**. The new pull-request build does not publish, sign with distribution secrets, or install on a user's device. For a future release, use the original signing identity and a version code strictly greater than the APK actually distributed, not the sample debug version. The optional Gradle properties are `d1vVersionName`, `d1vVersionCode` and `d1vSigningProperties` (an absolute path to a private properties file containing `storeFile`, `storePassword`, `keyAlias`, `keyPassword`). `storeFile` can be absolute or relative to that file. Never commit keys, properties files, APKs or account data. Release builds without an explicit signing configuration are unsigned.

Before switching the release workflow, smoke-test a signed in-place upgrade on a test Android device, a staging account's browser/OTP login, project/model switching and a host-approved paired turn (view/control, allow/deny, revoke, background/resume, offline). Verify old admin routes and accessibility independently. Fakes, UI tests, and cryptographic test vectors do not prove compatibility with a deployed relay or a particular host version.

See [interactive coverage and acceptance checklist](UI-PARITY.md) for screen-level details. The native terminal keeps one active shell per account/project target. It does not import legacy terminal history. Local host-side completion tests do not substitute for an Android device run.
