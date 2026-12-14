# Agent instructions: d1vai_app

The native app lives in `apple/` (SwiftUI, XcodeGen, one codebase for iOS, iPadOS and macOS).
The Flutter app at the repository root is the older client.

## Ship every macOS change to this Mac

When a feature or fix in the macOS app is finished and its checks pass, build a notarized DMG
of the latest code and install it into `/Applications`, replacing the copy that is there (the
build from before the fix). Do this without waiting to be asked. A change to the local daemon in
`../d1v-cli` counts too: the DMG bundles `d1vd`.

```bash
apple/scripts/build_dmg_apple_silicon.sh --install
```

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
