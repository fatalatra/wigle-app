#!/bin/bash
set -e
SRC=~/wigle-app-src; APP="/Applications/WiGLE Viewer.app"; cd "$SRC"
SDKV=$(xcrun --show-sdk-version)
swiftc -O makeicon.swift -o makeicon
rm -rf icon.iconset; mkdir icon.iconset
for s in 16 32 128 256 512; do ./makeicon $s icon.iconset/icon_${s}x${s}.png; ./makeicon $((s*2)) icon.iconset/icon_${s}x${s}@2x.png; done
iconutil -c icns icon.iconset -o AppIcon.icns
swiftc -O -parse-as-library -target arm64-apple-macos$SDKV main.swift -o WiGLEViewer
sed "s/__MINOS__/$SDKV/" Info.plist.in > Info.plist
pkill -x WiGLEViewer || true
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp WiGLEViewer "$APP/Contents/MacOS/"; cp AppIcon.icns "$APP/Contents/Resources/"; cp Info.plist "$APP/Contents/"
codesign --force --deep -s - "$APP"
xattr -cr "$APP"
touch "$APP"
echo "BUILD_OK minos=$SDKV"
