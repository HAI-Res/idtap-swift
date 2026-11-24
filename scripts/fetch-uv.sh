#!/bin/bash
# Fetch the pinned uv (Apple silicon) into vendor/uv/uv, checked against its SHA-256. The app's
# build copies it to Resources/bin/uv when it is there, so "Set Up Models" works on a Mac with
# nothing installed; scripts/release-macos.sh runs this before every release build. A development
# build without it uses a uv already on the Mac.
set -euo pipefail
version="0.12.13"
sha256="7e6ddb9316acc00f2296c82ff4d99977870ee34b2f0ddcae9444d714db9364ed"   # uv-aarch64-apple-darwin.tar.gz
root="$(cd "$(dirname "$0")/.." && pwd)"
dest="$root/vendor/uv"
if [ -x "$dest/uv" ] && [ "$(cat "$dest/VERSION" 2>/dev/null)" = "$version" ]; then exit 0; fi
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
curl -fsSL -o "$tmp/uv.tgz" "https://github.com/astral-sh/uv/releases/download/$version/uv-aarch64-apple-darwin.tar.gz"
got="$(shasum -a 256 "$tmp/uv.tgz" | cut -d' ' -f1)"
[ "$got" = "$sha256" ] || { echo "fetch-uv: the download's SHA-256 is $got, not the pinned $sha256" >&2; exit 1; }
tar -xzf "$tmp/uv.tgz" -C "$tmp"
mkdir -p "$dest"
cp "$tmp/uv-aarch64-apple-darwin/uv" "$dest/uv"
chmod 755 "$dest/uv"
echo "$version" > "$dest/VERSION"
echo "uv $version in $dest"
