#!/bin/bash
# HeyYoKey.app を作る。使い方: ./scripts/build-app.sh  (できたら build/HeyYoKey.app)
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHS=(--arch arm64 --arch x86_64)
swift build -c release "${ARCHS[@]}"
BIN="$(swift build -c release "${ARCHS[@]}" --show-bin-path)/HeyYoKey"

APP="build/HeyYoKey.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/HeyYoKey"
# ビルドした人のパスなどが入るデバッグ情報を外す
strip -S "$APP/Contents/MacOS/HeyYoKey"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp -R Resources/yoshio "$APP/Contents/Resources/yoshio"
cp -R Resources/sounds "$APP/Contents/Resources/sounds"
xattr -cr "$APP"
codesign --force --sign "${CODESIGN_IDENTITY:--}" "$APP"
echo "Built $APP"
