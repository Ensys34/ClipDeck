#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build.noindex
xcrun swiftc -swift-version 5 Sources/LinkedClipboard.swift Tests/LinkedClipboardSmoke.swift -o build.noindex/LinkedClipboardSmoke
build.noindex/LinkedClipboardSmoke
