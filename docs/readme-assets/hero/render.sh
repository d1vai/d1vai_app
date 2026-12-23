#!/usr/bin/env bash
# Draws hero.html to ../hero-{en,zh}-{light,dark}.png with headless Chrome.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
CHROME="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
PROFILE="$(mktemp -d)"
trap 'rm -rf "${PROFILE}"' EXIT
for lang in en zh; do
  for theme in light dark; do
    "${CHROME}" --headless=new --user-data-dir="${PROFILE}" --allow-file-access-from-files --hide-scrollbars \
      --default-background-color=00000000 --force-device-scale-factor=1.5 --window-size=1600,800 \
      --virtual-time-budget=2000 --screenshot="${PWD}/../hero-${lang}-${theme}.png" \
      "file://${PWD}/hero.html?lang=${lang}&theme=${theme}" 2>/dev/null
  done
done
