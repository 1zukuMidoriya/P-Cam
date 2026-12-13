#!/bin/sh
# Compiles the pure-Swift colour + film modules with the checks in Tools/ColorTests and runs them.
set -e
cd "$(dirname "$0")/.."
OUT="${TMPDIR:-/tmp}/argent-color-tests"
# LUTLibrary stores imported LUTs on the device and depends on app types, so it is left out.
FILM=$(ls Argent/Film/*.swift | grep -v LUTLibrary.swift)
swiftc -O -o "$OUT" Argent/Color/*.swift $FILM Tools/ColorTests/main.swift
"$OUT"
