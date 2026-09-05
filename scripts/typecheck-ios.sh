#!/bin/bash
# Typecheck IDTAPCanvas (and IDTAPScore, which it imports) against the iOS SDK.
#
# `swift build` only builds macOS and the iOS *platform* is not installed on this Mac
# (xcodebuild -destination 'generic/platform=iOS' fails with "iOS 26.5 is not installed"),
# but the iOS SDK itself is there, so the compiler can still check the `#if canImport(UIKit)`
# half of the package — the gesture handlers, UIEditMenuInteraction, UIViewRepresentable.
#
# The two modules are typechecked as one (the `import IDTAPScore` line is stripped) because
# this is a syntax/API check, not a build.
#
#   bash scripts/typecheck-ios.sh
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cp "$root"/Sources/IDTAPCanvas/*.swift "$root"/Sources/IDTAPScore/*.swift "$work"/
sed -i '' 's/^import IDTAPScore$//' "$work"/*.swift
swiftc -sdk "$sdk" -target arm64-apple-ios18.0 -swift-version 5 -typecheck "$work"/*.swift
echo "IDTAPCanvas typechecks against $(basename "$sdk")"
