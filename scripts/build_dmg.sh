#!/bin/bash
# Builds a Release (universal arm64 + x86_64) Ringtone Studio.app and packages it as a DMG.
# Usage: scripts/build_dmg.sh            → dist/RingtoneStudio-<version>.dmg
# The app is ad-hoc signed (not notarized); other Macs will show a Gatekeeper warning.
set -euo pipefail
cd "$(dirname "$0")/.."
DERIVED="build/ReleaseDerivedData"
xcodebuild -project RingtoneStudio.xcodeproj -scheme RingtoneStudio -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$DERIVED" clean build | tail -3
APP="$DERIVED/Build/Products/Release/Ringtone Studio.app"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")
mkdir -p dist
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
DMG="dist/RingtoneStudio-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -volname "Ringtone Studio" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
echo "Architectures: $(lipo -archs "$APP/Contents/MacOS/Ringtone Studio")"
echo "Created $DMG ($(du -h "$DMG" | cut -f1))"
