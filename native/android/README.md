# D1V for Android (native)

A Kotlin / Jetpack Compose client for D1V cloud projects and coding sessions on a paired computer. The Android app **does not run a local agent** and does not offer screen sharing or unrestricted remote desktop. A connected computer runs its own daemon and retains final authority over actions. No Flutter SDK, Dart runtime, Android NDK, production key, or account is required to build.

For the native interaction and performance review, see [UX and performance](UX-PERFORMANCE.md), including the reproducible stream fixture and synthetic device evidence.

## Local development

1. Install a JDK 17, Android SDK command-line tools and Android Studio (optional). Set `JAVA_HOME` and `ANDROID_HOME` to these installations. In Android Studio open **this directory**.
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
- Voice input uses the phone's own speech service (often Google's), which may send the audio to its servers. D1V asks for the microphone on the first tap, keeps no recording and hides the button where there is no such service.
- Android Keystore protects local credentials; Android backup is disabled. The `ai.d1v.d1vaiapp` application ID, launcher icon and `d1vai://login` callback match the Flutter client it replaced. Legacy Flutter credentials are imported only from the application's private login preferences on signed in-place upgrades; signing out and back in is the fallback.
- The cloud data layer uses the production Apple/Flutter wire contracts, not a mock backend in production code. Pages that still use the official site open in the system browser without placing Android credentials in the URL; separate web sign-in can be required.

## Translations

English is in `app/src/main/res/values/`; `values-zh-rCN` and `values-ja` mirror it file by file. Each of the
other languages is one `values-*/strings.xml`. A new string needs all of them: lint fails on a missing
plural quantity, and a missing string falls back to English.

## Coverage

[UI-PARITY.md](UI-PARITY.md) lists what is native, what is still missing compared with the iPhone app, and
what is still to be checked on real devices. [DESIGN.md](DESIGN.md) has the design rules,
the components and the structure.

To look at the app without an account, open the demo in a debug build:

```sh
adb shell am start -n ai.d1v.d1vaiapp/ai.d1v.android.demo.DemoActivity
```

## Source map

| Directory | Responsibility |
| --- | --- |
| `app/src/main/java/ai/d1v/android/data` | Account-scoped cloud HTTPS/WebSocket calls, PKCE, storage, model and project context |
| `…/ui` | Design system, navigation and the screens, one file prefix per feature |
| `…/remote` | Relay subscription, host trust, pairing, lifecycle, remote daemon session RPCs and UI |
| `…/remote/crypto` | Wire-compatible adapter around the Noise protocol library; interoperability checks use Apple/daemon fixtures |
| `app/src/debug` | The demo: made-up replies behind the real client |
| `app/src/test`, `app/src/androidTest` | JVM protocol tests and pictures of every screen; tests that need a device |

Reference: `apple/D1V` and `apple/D1VTests` (especially `RemoteComputersTests`, `RemoteTransportTests` and `remote-vectors.json`).

## Releases

`.github/workflows/android-release.yml` publishes the APK. It runs when a push to `main` changes the app
(not only its documents) or the workflow itself:

1. Unit tests, and a release build signed with the key of every earlier D1V APK. The certificate is checked.
2. On an emulator, the APK the website serves now is installed, the new one is installed over it and started.
   This catches a wrong key, a version code that does not rise, and a crash in the minified build.
3. The APK is kept in a prerelease of its own, `android-v<version>-build.<code>`, and replaces `D1V.apk` in the
   latest release, which <https://www.d1v.ai/download/android> serves.

The version name is `d1vVersionName` in `gradle.properties`; raise it for a new version. The version code is
1000 plus the number of the workflow run, so it always rises. Android refuses an older version code: to undo
a release, revert the change and let the workflow publish again.

Installed apps update themselves: they ask `https://api.d1v.ai/api/desktop/updates/android` (`desktop_updates.py`
in the backend, which reads these prereleases), download the APK, check it and offer it. For each release:

- Write what is new in `app/src/main/res/raw/whats_new.json`, in English and Chinese. The update sheet shows it
  before the update and the app once after it.
- `d1vUpdateRequired=true` in `gradle.properties` makes the update required: older apps show nothing else until it
  is installed. Set it back to `false` for the next release; the older one stays required.
- To require an update without a release, put the feed's answer with a higher `requiredCode` into
  `android-stable.json` on the server (see `docs/native-updates.zh-CN.md`), and remove the file afterwards:
  while it is there, it hides newer releases.

The backend copies each new build to D1V Storage (the first request for the feed starts it) and in mainland China
the feed and the website's download button point there, with GitHub as the second choice. The copies are listed in
`desktop-mirrors/` on the server.

Versions up to 2.2.0 have no update check and must be updated by hand once.

To try a branch, run the workflow on it by hand: it does steps 1 and 2 and keeps the signed APK as an artifact.

Local release builds are unsigned unless `-Pd1vSigningProperties` names a private properties file with
`storeFile`, `storePassword`, `keyAlias` and `keyPassword`. Never commit keys, properties files or APKs.

The native terminal keeps one active shell per account and project. It does not import legacy terminal history.
