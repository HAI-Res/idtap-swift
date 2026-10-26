#!/bin/bash
# Screenshot a page of the web harness (scripts/web-harness.mjs) with headless Chrome, at the
# app's default window size and 2x, with a throwaway profile.
#   bash scripts/webshot.sh "/editor?id=<transcription id>" out.png [virtual-time budget ms]
set -euo pipefail
profile="$(mktemp -d)"
trap 'rm -rf "$profile"' EXIT
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --user-data-dir="$profile" \
  --window-size=1180,752 --force-device-scale-factor=2 --hide-scrollbars \
  --virtual-time-budget="${3:-40000}" --screenshot="$2" "http://127.0.0.1:${PORT:-8765}$1" >/dev/null 2>&1
echo "$2"
