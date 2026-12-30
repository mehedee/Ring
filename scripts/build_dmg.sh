#!/bin/bash
# Builds, signs and packages the universal app. Output: dist/Ring-<version>.dmg
# SIGN_ID   signing identity, default "Developer ID Application". Use SIGN_ID=- for a local ad-hoc build.
# NOTARY_PROFILE   optional profile saved with `xcrun notarytool store-credentials`. When set, the DMG is notarized too.
set -euo pipefail
cd "$(dirname "$0")/.."
export SIGN_ID="${SIGN_ID:-Developer ID Application}"
DERIVED="build/release"
STAGE="build/stage"
rm -rf build/stage
mkdir -p "$STAGE" dist
xcodegen generate >/dev/null
xcodebuild -project RingtoneStudio.xcodeproj -scheme RingtoneStudio -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$DERIVED" build > build/release.log 2>&1 \
  || { grep error: build/release.log; exit 1; }
APP="$STAGE/Ring.app"
ditto "$DERIVED/Build/Products/Release/Ring.app" "$APP"
scripts/bundle_youtube_helpers.sh "$APP"
ln -s /Applications "$STAGE/Applications"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")
DMG="dist/Ring-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -volname Ring -srcfolder "$STAGE" -format ULFO "$DMG" >/dev/null
if [[ "$SIGN_ID" != "-" ]]; then
  codesign --force --timestamp --sign "$SIGN_ID" "$DMG"
fi
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
fi
echo "$DMG ($(du -h "$DMG" | cut -f1), $(lipo -archs "$APP/Contents/MacOS/Ring"))"
