# Agent instructions: d1vai_app

The native app lives in `apple/` (SwiftUI, XcodeGen, one codebase for iOS, iPadOS and macOS).
The native Windows app lives in `winui/` (WinUI 3).
The native Android app lives in `native/android/` (Kotlin, Jetpack Compose).

The Flutter client these replaced was removed on 2026-12-26; `3d64ae1d` is a commit that still has it.

A push to `main` that changes `native/android/` builds, checks and publishes the APK by itself
(`.github/workflows/android-release.yml`), and the website serves it at once. Merge only what may
go to users. The version name is `d1vVersionName` in `native/android/gradle.properties`.
The website reads `D1V.apk` and `D1V.dmg` from the latest release, so a new Mac release must carry
over the `D1V.apk` of the release before it.

## Ship every macOS change to this Mac

When a batch of features or fixes in the macOS app is finished and its checks pass, build a
notarized copy of the latest code and install it into `/Applications`, replacing the copy that
is there. Do this without waiting to be asked. A change to the local daemon in `../d1v-cli`
counts too: the app bundles `d1vd`.

Package once per batch, not once per fix: while iterating, check each change in the debug
build (for voice, the silent rehearsals), and notarize and install when the batch is done or
the user wants to try it.

```bash
apple/scripts/build_dmg_apple_silicon.sh --install --app-only   # this Mac: one notarization, no dmg
apple/scripts/build_dmg_apple_silicon.sh --install              # also the dmg, for a release
```

- `--app-only` notarizes and staples the app and skips the dmg and its second notarization.
  Use it for work in progress on this Mac; build the dmg when the build is handed to anyone.
- The script prints how long each stage took, and reuses the `d1vd` it built for the same
  clean `d1v-cli` commit.

- The script builds the Developer ID (`ReleaseDirect`) app with `d1vd` bundled, signs, notarizes
  and staples it, writes `apple/build/release/D1V-AppleSilicon.dmg`, then quits D1V, moves the
  installed `/Applications/D1V.app` to the Trash (recoverable), copies the new build in and
  opens it. It also waits for the old `d1vd` to exit.
- Run it on the Mac's own architecture (`build_dmg_intel.sh` for Intel Macs; `--install` refuses
  the other kind). Build the other architecture's DMG without `--install` only when a release
  needs it.
- Notarization needs the App Store Connect API key (`~/.appstoreconnect/admin.env`, or
  `--env-file`). If signing or notarization fails, report it; do not ship an unnotarized build.
- After installing, open the app and check the change in the installed copy, not only in a
  debug build.
- If D1V is busy (a running local session, an unsaved edit), say so and ask before replacing it;
  `--install-only` installs the last build later.
- `apple/build/` is git-ignored. Never commit DMGs, archives or signing material.

## Computer use lives in its own package

Reading and operating other Mac apps is [d1vai/MacControl](https://github.com/d1vai/MacControl),
pinned by version in `apple/project.yml`. Only the tools, the grants, the confirmations and the UI are
here (`D1V/Features/ComputerUse`, `D1V/Core/LocalAgent/ComputerUse`). To change the driver, work in a
checkout of that repository, run `swift test` and `bash Bench/run.sh` there, tag a release, then raise
`exactVersion`. For a local try, point `path:` at the checkout and do not commit that.

## Checks before that

```bash
apple/scripts/test.sh --changed    # while working: only test classes that mention the changed code
apple/scripts/test.sh NAME...      # only these: Class or Class/testMethod
apple/scripts/test.sh              # before a commit: everything, and the iOS Simulator build
```

- The full run splits the tests over several processes and runs `LocalPerformanceTests` alone
  afterwards: it only prints measurements, and they are wrong while other tests use the CPU.
- The tests stay in the background: the copy of D1V they run in never takes the focus, has no Dock
  icon and keeps its windows transparent, so the Mac can be used meanwhile. Run them with the
  script; from Xcode the icon shows in the Dock for a moment.
- `--changed` is a guess from type names. It does not replace the full run.
- Logs are in `apple/build/test-logs/`.
- Run the full tests and the packaging script in the background and go on with other work. Commit
  first, so the packaging script can reuse its `d1vd`, and build without `--install`; install with
  `--install-only` once D1V is idle.

New user-facing strings get a Simplified Chinese entry in `apple/D1V/Resources/Localizable.xcstrings`.
Commit messages in this repository are in English.
