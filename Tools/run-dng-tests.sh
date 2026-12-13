#!/bin/sh
# Compiles the pure-Swift colour module and the DNG metadata parser with the checks in Tools/DNGTests and runs them.
# Argent/Film comes along because Argent/Color/ColorPipeline.swift refers to it.
# Any DNG paths given as arguments are parsed, printed and sanity-checked as well.
set -e
# Sample paths are resolved from where the script was called, before it moves to the project root.
START="$(pwd)"
cd "$(dirname "$0")/.."
OUT="${TMPDIR:-/tmp}/argent-dng-tests"
swiftc -O -o "$OUT" Argent/Color/*.swift Argent/Film/*.swift Argent/Capture/DNGMetadata.swift Argent/Capture/BayerLevels.swift Tools/DNGTests/main.swift
cd "$START"
"$OUT" "$@"
