#!/bin/zsh
# Builds build/QuotaBar.app.
set -euo pipefail
cd "${0:A:h}"
swift build -c release
app=build/QuotaBar.app
mkdir -p $app/Contents/MacOS
cp .build/release/QuotaBar $app/Contents/MacOS/QuotaBar
cp Info.plist $app/Contents/Info.plist
codesign --force --sign - $app
echo "Built $PWD/$app"
