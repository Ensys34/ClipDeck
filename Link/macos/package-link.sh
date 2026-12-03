#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
version=0.5.0
app="${LINK_APP:-$PWD/build.noindex/release-$version/ClipDeck Link.app}"
if [[ ! -x "$app/Contents/MacOS/ClipDeck Link" ]]; then bash build-link.sh; fi
codesign --verify --deep --strict "$app"
output="${LINK_OUTPUT:-$PWD/dist}"
mkdir -p "$output" "$PWD/build.noindex"
out="$output/ClipDeck-Link-$version-macOS.dmg"
stage="$(mktemp -d "$PWD/build.noindex/dmg.XXXXXX")"
ditto "$app" "$stage/ClipDeck Link.app"
ln -s /Applications "$stage/Программы"
hdiutil create -ov -quiet -volname "ClipDeck Link" -srcfolder "$stage" -format UDZO "$out"
hdiutil verify "$out"
printf 'Package: %s\n' "$out"
