#!/bin/bash
# 配布用の zip を作る (ad-hoc 署名。個人の証明書は入れない)
set -euo pipefail
cd "$(dirname "$0")/.."
CODESIGN_IDENTITY=- ./scripts/build-app.sh
VERSION="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
mkdir -p dist
ZIP="dist/HeyYoKey-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --norsrc --keepParent build/HeyYoKey.app "$ZIP"
echo "Created $ZIP"
