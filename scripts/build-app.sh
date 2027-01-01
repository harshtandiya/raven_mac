#!/bin/bash
# scripts/build-app.sh          build/Raven.app: the release build, only if scripts/check-release.sh passes it
# scripts/build-app.sh debug    "build-dev/Raven Dev.app": for working on it, with its own bundle id and a badged icon
# scripts/build-app.sh --check  builds and checks the release, and keeps nothing
# Ad-hoc signed with the App Sandbox on. A build that fails leaves the old app alone.
set -euo pipefail
cd "$(dirname "$0")/.."
mode="${1:-release}"
case "$mode" in
  release|--check) config=release ;;
  debug) config=debug ;;
  *) echo "usage: scripts/build-app.sh [release|debug|--check]" >&2; exit 2 ;;
esac

scripts/swift.sh build -c "$config" --product RavenMac
bin="$(scripts/swift.sh build -c "$config" --show-bin-path)"
mkdir -p .build
tmp="$(mktemp -d .build/app.XXXXXX)"
trap 'rm -rf "$tmp"' EXIT

app="$tmp/Raven.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/RavenMac" "$app/Contents/MacOS/Raven"
cp scripts/Info.plist "$app/Contents/Info.plist"

if [ "$mode" = debug ]; then
  plutil -replace CFBundleIdentifier -string local.raven-mac.dev "$app/Contents/Info.plist"
  plutil -replace CFBundleName -string "Raven Dev" "$app/Contents/Info.plist"
  iconutil -c iconset scripts/AppIcon.icns -o "$tmp/dev.iconset"
  CLANG_MODULE_CACHE_PATH="$PWD/.build/script-cache" xcrun swift scripts/dev-icon.swift "$tmp/dev.iconset"
  iconutil -c icns "$tmp/dev.iconset" -o "$app/Contents/Resources/AppIcon.icns"
  # Pictures to look at, taken back out of the finished icon.
  iconutil -c iconset "$app/Contents/Resources/AppIcon.icns" -o "$tmp/made.iconset"
  mkdir -p .local/ui
  for pair in 1024=512x512@2x 128=128x128 32=32x32 16=16x16; do
    cp "$tmp/made.iconset/icon_${pair#*=}.png" ".local/ui/dev-icon-${pair%=*}.png"
  done
  out="build-dev/Raven Dev.app"
else
  cp scripts/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
  out=build/Raven.app
fi

codesign --force --sign - --entitlements scripts/Raven.entitlements "$app"
if [ "$config" = release ]; then scripts/check-release.sh "$app"; fi
if [ "$mode" = --check ]; then exit 0; fi

mkdir -p "$(dirname "$out")"
rm -rf "$out"
mv "$app" "$out"
echo "Built $out"
