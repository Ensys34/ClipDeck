#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build.noindex
sdk="$(xcrun --sdk macosx --show-sdk-path)"
app="$PWD/build.noindex/ClipDeck.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/Info.plist"
xcrun swiftc -swift-version 5 -O -sdk "$sdk" -target "$(uname -m)-apple-macos13.0" Sources/*.swift \
  -framework Carbon -o "$app/Contents/MacOS/ClipDeck"
if [[ -e Assets/AppIcon.icns ]]; then cp Assets/AppIcon.icns "$app/Contents/Resources/"; fi
codesign --force --sign - "$app"
"$app/Contents/MacOS/ClipDeck" --self-test
printf 'Сборка: %s\n' "$app"
