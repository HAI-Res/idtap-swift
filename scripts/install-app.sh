#!/bin/bash
# Build the macOS app in Release (optimised: much faster than the Debug build) and install it
# as ~/Applications/IDTAP.app, so it opens from Spotlight, Launchpad or the Dock.
# Run it again after pulling or changing code to update the installed app.
#
#   bash scripts/install-app.sh
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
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
# Quit a running copy of the installed app first, so the new one replaces it cleanly.
pkill -f "$dest/Contents/MacOS/" 2>/dev/null && sleep 1 || true
rm -rf "$dest"
ditto "$app" "$dest"
echo "Installed $dest ($(git -C "$root" rev-parse --short HEAD) on $(git -C "$root" branch --show-current))"
