#!/bin/bash
# アプリアイコンを作り直す (Resources/AppIcon.icns と docs/icon.png)
set -euo pipefail
cd "$(dirname "$0")/.."
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/AppIcon.iconset"
swiftc -parse-as-library tools/make-icon.swift tools/icon-art.swift Sources/HeyYoKey/Overlay.swift -o "$TMP/make-icon"
"$TMP/make-icon" Resources/yoshio "$TMP/AppIcon.iconset" docs/icon.png
iconutil -c icns "$TMP/AppIcon.iconset" -o Resources/AppIcon.icns
echo "できたよ: Resources/AppIcon.icns"
