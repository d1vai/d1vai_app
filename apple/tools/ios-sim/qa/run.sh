#!/bin/bash
# From apple/, on an Apple Silicon host with an iOS runtime and the iPhone 18 Pro Max profile.
set -euo pipefail
cd "$(dirname "$0")/../../.."
dir=$(mktemp -d)
id=""
cleanup() {
  if [[ -n "$id" ]]; then
    xcrun simctl shutdown "$id" || true
    xcrun simctl delete "$id"
  fi
  rm -rf "$dir"
}
trap cleanup EXIT
app="$dir/Interaction.app"
mkdir "$app"
cp tools/ios-sim/qa/Info.plist "$app/"
xcrun --sdk iphonesimulator swiftc -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
  -target arm64-apple-ios17.0-simulator tools/ios-sim/qa/main.swift -o "$app/Interaction"
codesign -s - --force "$app"
id=$(xcrun simctl create D1V-Interaction-QA com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro-Max)
xcrun simctl bootstatus "$id" -b
xcrun simctl install "$id" "$app"
TEST_RUNNER_D1V_SIM_QA="$id" xcodebuild test -project D1V.xcodeproj -scheme D1V \
  -destination 'platform=macOS,arch=arm64' D1V_DISTRIBUTION_FLAGS=DIRECT_DISTRIBUTION \
  D1V_MACOS_ENTITLEMENTS=D1V/Resources/D1V-macOS-Direct.entitlements \
  -only-testing:D1VTests/SimulatorInteractionTests
