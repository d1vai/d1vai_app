# Agent instructions: d1vai_app

The native app lives in `apple/` (SwiftUI, XcodeGen, one codebase for iOS, iPadOS and macOS).
The native Windows app lives in `winui/` (WinUI 3).

The older Flutter client lives in `flutter/`. This is a temporary arrangement: it stays only until
the native clients cover its platforms (the Android APK is still built from it). New desktop and
iOS work goes in `apple/` and `winui/`. Run every `flutter` and `tool/` command from `flutter/`;
see `flutter/README.md`.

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

## Checks before that

From `apple/`:

```bash
xcodegen generate
TEST_RUNNER_D1VD_BIN=<d1v-cli>/target/debug/d1vd xcodebuild test -project D1V.xcodeproj -scheme D1V \
  -destination 'platform=macOS,arch=arm64' \
  D1V_DISTRIBUTION_FLAGS=DIRECT_DISTRIBUTION D1V_MACOS_ENTITLEMENTS=D1V/Resources/D1V-macOS-Direct.entitlements \
  -skip-testing:D1VTests/StoreKitFlowTests
xcodebuild -project D1V.xcodeproj -scheme D1V -destination 'generic/platform=iOS Simulator' build
```

New user-facing strings get a Simplified Chinese entry in `apple/D1V/Resources/Localizable.xcstrings`.
Commit messages in this repository are in English.
