#!/bin/zsh
# Builds Pulse.app (menu bar app + desktop widget extension) with the Command Line Tools — no Xcode needed.
set -euo pipefail
cd "$(dirname "$0")"
OUT=build/Pulse.app
TARGET=arm64-apple-macos14.0
FLAGS=(-swift-version 5 -target $TARGET -O -parse-as-library -suppress-warnings)

rm -rf build && mkdir -p $OUT/Contents/{MacOS,Resources,PlugIns}
WX=$OUT/Contents/PlugIns/PulseWidget.appex
mkdir -p $WX/Contents/MacOS

echo "→ Compiling app"
swiftc $FLAGS -module-name Pulse Sources/Shared/*.swift Sources/App/*.swift -o $OUT/Contents/MacOS/Pulse
echo "→ Compiling widget"
swiftc $FLAGS -application-extension -module-name PulseWidget Sources/Shared/*.swift Sources/Widget/*.swift -o $WX/Contents/MacOS/PulseWidget

cp Resources/App-Info.plist $OUT/Contents/Info.plist
cp Resources/Widget-Info.plist $WX/Contents/Info.plist
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns $OUT/Contents/Resources/

echo "→ Signing (ad-hoc, local only)"
codesign --force --sign - --entitlements Resources/Widget.entitlements $WX
codesign --force --sign - $OUT
codesign --verify --deep --strict $OUT && echo "✓ Built $OUT"
