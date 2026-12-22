#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
out=$(mktemp -d)
tag=D1VProbe-$(uuidgen)
mkdir "$out/$tag"
swiftc -j 4 Sources/MacControl/*.swift Bench/Applications.swift -o "$out/probe"
echo "Temporary test folder and editor profile: $out"
printf '%s' "$tag" >"$out/$tag/$tag.txt"
touch "$out/$tag/$tag-A.txt" "$out/$tag/$tag-B.txt"
open -g "$out/$tag"
open -g -a TextEdit "$out/$tag/$tag.txt"
open -gn -a 'Visual Studio Code' --args --user-data-dir="$out/profile" --disable-extensions --skip-welcome --skip-release-notes "$out/$tag/$tag-A.txt" "$out/$tag/$tag-B.txt"
sleep 6
"$out/probe" "$tag"
