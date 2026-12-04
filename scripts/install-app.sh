#!/bin/bash
# Build the macOS app in Release (optimised: much faster than the Debug build) and install it
# as ~/Applications/IDTAP.app, so it opens from Spotlight, Launchpad or the Dock.
# Run it again after pulling or changing code to update the installed app.
#
#   bash scripts/install-app.sh
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
"$root/scripts/build-klatt.sh"
cd "$root/Apps"
xcodegen generate >/dev/null
log="$(mktemp)"
if ! xcodebuild -scheme IDTAP-macOS -configuration Release -derivedDataPath "$root/.build-xcode" build >"$log" 2>&1; then
    grep -E "error:" "$log" | sort -u | head -20
    echo "Build failed; full log: $log"
    exit 1
fi
rm -f "$log"
app="$root/.build-xcode/Build/Products/Release/IDTAP-macOS.app"
dest="$HOME/Applications/IDTAP.app"
mkdir -p "$HOME/Applications"
# Quit a running copy of the installed app first, so the new one replaces it cleanly. Ask it to
# quit, as the Quit menu does, so it can prompt about unsaved changes; stop if that is cancelled.
# (The first time, macOS may ask whether Terminal may control IDTAP.)
running() { pgrep -f "$dest/Contents/MacOS/" >/dev/null; }
if running; then
    echo "Quitting the running IDTAP..."
    if ! osascript -e "tell application \"$dest\" to quit" >/dev/null 2>&1; then
        echo "IDTAP did not quit (unsaved changes, or Terminal may not control it). Quit it yourself, then run this again."
        exit 1
    fi
    for _ in $(seq 30); do running || break; sleep 1; done
    if running; then
        echo "IDTAP is still running. Quit it yourself, then run this again."
        exit 1
    fi
fi
rm -rf "$dest"
ditto "$app" "$dest"
echo "Installed $dest ($(git -C "$root" rev-parse --short HEAD) on $(git -C "$root" branch --show-current))"
