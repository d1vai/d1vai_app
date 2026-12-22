#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'if [ -n "${pid:-}" ]; then kill "$pid" || true; fi; rm -rf "$out"' EXIT
swiftc Bench/Fixture.swift -o "$out/fixture"
swiftc -j 4 Sources/MacControl/*.swift Bench/Probe.swift -o "$out/probe"
"$out/fixture" &
pid=$!
sleep 1
"$out/probe" "$pid"
