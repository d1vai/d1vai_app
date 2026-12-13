#!/usr/bin/env bash
# Build, notarize and package D1V for Apple silicon Macs (arm64): apple/build/release/D1V-AppleSilicon.dmg.
# Takes the options of build_dmg.sh, e.g. --install to replace /Applications/D1V.app on this Mac.
set -euo pipefail
exec "$(dirname "${BASH_SOURCE[0]}")/build_dmg.sh" --arch arm64 "$@"
