#!/bin/bash
# Builds build/Raven.app, ad-hoc signed with the App Sandbox on.
# Usage: scripts/build-app.sh [debug|release]
set -euo pipefail
cd "$(dirname "$0")/.."
config="${1:-release}"
scripts/swift.sh build -c "$config" --product RavenMac
bin="$(scripts/swift.sh build -c "$config" --show-bin-path)"
app=build/Raven.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/RavenMac" "$app/Contents/MacOS/Raven"
cp scripts/Info.plist "$app/Contents/Info.plist"
[ -f scripts/AppIcon.icns ] && cp scripts/AppIcon.icns "$app/Contents/Resources/"
codesign --force --sign - --entitlements scripts/Raven.entitlements "$app"
echo "Built $app"
