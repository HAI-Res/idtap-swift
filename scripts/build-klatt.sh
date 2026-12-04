#!/bin/sh
# Builds vendor/IdtapKlatt.xcframework: IDTAP's Klatt voice (HAI-Res/idtap-klatt, Rust) at the commit in
# KLATT_COMMIT, as a static library for macOS and the iOS simulator (arm64 and x86_64) and iOS. The package links
# it (Package.swift, binary target IdtapKlatt), so run this once before `swift build`, and again after
# KLATT_COMMIT changes. Not committed (vendor/ is ignored): it is 9 MB of build output.
#
# Needs git access to the crate (it is private) and Rust (rustup; the crate's script adds the targets).
#   IDTAP_KLATT_DIR=/path/to/idtap-klatt   build from a local checkout (it must be at that commit)
#   IDTAP_KLATT_TOKEN=...                  a token that can read the crate, for CI
set -eu
cd "$(dirname "$0")/.."
COMMIT=$(tr -d '[:space:]' < KLATT_COMMIT)
STAMP=vendor/IdtapKlatt.xcframework/KLATT_COMMIT
if [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$COMMIT" ]; then
  echo "vendor/IdtapKlatt.xcframework is at $COMMIT"; exit 0
fi
export PATH="$HOME/.cargo/bin:/opt/homebrew/opt/rustup/bin:$PATH"
if [ -n "${IDTAP_KLATT_DIR:-}" ]; then
  SRC=$IDTAP_KLATT_DIR
  [ "$(git -C "$SRC" rev-parse HEAD)" = "$COMMIT" ] || { echo "$SRC is not at $COMMIT" >&2; exit 1; }
else
  SRC=$(mktemp -d)/idtap-klatt
  URL=https://github.com/HAI-Res/idtap-klatt
  [ -n "${IDTAP_KLATT_TOKEN:-}" ] && URL=https://x-access-token:${IDTAP_KLATT_TOKEN}@github.com/HAI-Res/idtap-klatt
  git clone -q "$URL" "$SRC"
  git -C "$SRC" checkout -q "$COMMIT"
fi
"$SRC/tools/build_xcframework.sh"
rm -rf vendor/IdtapKlatt.xcframework
mkdir -p vendor
cp -R "$SRC/dist/IdtapKlatt.xcframework" vendor/
echo "$COMMIT" > "$STAMP"
echo "built vendor/IdtapKlatt.xcframework at $COMMIT"
