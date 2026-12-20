#!/bin/bash
set -euo pipefail
target="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers/d1v-ios-sim"
if [[ "$PLATFORM_NAME" != macosx || " ${SWIFT_ACTIVE_COMPILATION_CONDITIONS:-} " != *" DIRECT_DISTRIBUTION "* ]]; then
  rm -f "$target"
  exit 0
fi
mkdir -p "$(dirname "$target")"
flags=()
for arch in $ARCHS; do flags+=(-arch "$arch"); done
xcrun --sdk macosx clang "${flags[@]}" -fobjc-arc -fblocks -Os -mmacosx-version-min=14.0 \
  -framework Foundation -framework IOSurface -framework Accelerate \
  "$SRCROOT/tools/ios-sim/main.m" -o "$target"
codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" --options runtime --identifier ai.d1v.ios-sim "$target"
