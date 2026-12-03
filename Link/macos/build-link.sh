#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app="$PWD/build.noindex/release-0.5.0/ClipDeck Link.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/Info.plist"
for prop in CFBundleDisplayName CFBundleName; do
  /usr/libexec/PlistBuddy -c "Set :$prop ClipDeck Link" "$app/Contents/Info.plist"
done
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier local.danild.clipdeck.link" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleExecutable ClipDeck Link" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString 0.5.0" "$app/Contents/Info.plist"
go="$(command -v go || true)"
if [[ -x "$PWD/build.noindex/toolchain/go/bin/go" ]]; then go="$PWD/build.noindex/toolchain/go/bin/go"; fi
[[ -n "$go" ]] || { echo "Go toolchain required"; exit 1; }
root="$PWD"
transport="$root/../Transport"
(cd "$transport"; GOTOOLCHAIN=local GOMODCACHE="$root/build.noindex/go-mod" GOCACHE="$root/build.noindex/go-cache" "$go" build -trimpath -o "$app/Contents/MacOS/linkwire" .)
xcrun swiftc -swift-version 5 -O -target "$(uname -m)-apple-macos13.0" Sources/*.swift -framework Carbon -o "$app/Contents/MacOS/ClipDeck Link"
if [[ -f Assets/AppIcon.icns ]]; then cp Assets/AppIcon.icns "$app/Contents/Resources/"; fi
codesign --force --sign - "$app/Contents/MacOS/linkwire"
codesign --force --sign - "$app"
"$app/Contents/MacOS/ClipDeck Link" --self-test
printf 'Built separate app: %s\n' "$app"
