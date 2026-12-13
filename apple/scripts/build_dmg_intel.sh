#!/usr/bin/env bash
# Build, notarize and package D1V for Intel Macs (x86_64): apple/build/release/D1V-Intel.dmg.
# Takes the options of build_dmg.sh, e.g. --install to replace /Applications/D1V.app on this Mac.
set -euo pipefail
exec "$(dirname "${BASH_SOURCE[0]}")/build_dmg.sh" --arch x86_64 "$@"
