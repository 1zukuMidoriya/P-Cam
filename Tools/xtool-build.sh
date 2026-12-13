#!/bin/sh
# Builds Argent with xtool (https://xtool.sh). Run from the project root on Linux, WSL or macOS.
# One-time setup first: install Swift 6.4 and xtool, download Xcode.xip, then run `xtool setup`.
set -e
cd "$(dirname "$0")/.."
command -v xtool >/dev/null || { echo "xtool is not installed: https://xtool.sh/documentation/xtooldocs/installation-linux"; exit 1; }
swift sdk list | grep -q darwin || { echo "No iOS SDK yet: run 'xtool setup' and give it the path to Xcode.xip."; exit 1; }

case "$1" in
  run)   xtool dev ;;                 # build, sign with your Apple ID, install and launch on a connected iPhone
  ipa)   xtool dev build --sign --ipa ;;
  *)     xtool dev build ;;           # unsigned build: checks that everything compiles
esac
