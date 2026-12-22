# D1V Flutter client

The older client for [d1v.ai](https://www.d1v.ai), written in Flutter. The Android APK (`D1V.apk`)
is still built from it.

**This folder is temporary.** The native clients are replacing this app, and it stays here only
until they cover the platforms it serves.

- New iOS, iPadOS and macOS work goes in [`apple/`](../apple) (SwiftUI).
- New Windows work goes in [`winui/`](../winui) (WinUI 3).
- Changes here should be limited to keeping the Flutter app working, Android included.

## Set up

You need the Flutter SDK (Dart 3.10 or later), plus the Android SDK and JDK 17 for Android or Xcode
and CocoaPods for iOS and macOS. The Android workflow pins the Flutter version it builds with in
[`android-release.yml`](../.github/workflows/android-release.yml).

Run every command below from this folder:

```bash
cd flutter
git submodule update --init third_party/flutter_monaco
flutter pub get
```

If you had a checkout from before the app moved here, move your ignored local files too:
`.env/dev.json`, `android/key.properties` and `secrets/` now belong under `flutter/`.

## Run

```bash
flutter run
flutter run --dart-define-from-file=.env/dev.json   # with local Stripe values
```

Copy `.env/dev.example.json` to `.env/dev.json` and fill it in first. The file is git-ignored.

## Test

```bash
flutter analyze
flutter test
bash tool/verify_terminal_release.sh   # the gate the release workflows run
```

## Build

```bash
flutter build apk --debug
flutter build apk --release
```

A release APK is signed with the upload key when `android/key.properties` exists (see
`android/key.properties.example`), and with the debug key otherwise. The published APK comes from the
"Build Android APK" workflow.

## More

- [Developer guide](docs/DEVELOPER_GUIDE.md)
- [Editor submodule](docs/third_party/flutter-monaco.md)
- [Localized screenshots](docs/MULTILINGUAL_SCREENSHOTS.md)
