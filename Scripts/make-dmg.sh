#!/bin/zsh
# Desktop build → DMG for a GitHub release: signed with Developer ID, not notarized.
# Notarizing is optional and needs a one-time setup (stores your app-specific password in the Keychain as profile "glassmusic-notary"):
#   xcrun notarytool store-credentials glassmusic-notary --apple-id <email> --team-id 3DZ9GRBWYR
# Usage: ./Scripts/make-dmg.sh             (signed)
#        ./Scripts/make-dmg.sh --notarize  (signed + notarized)
set -euo pipefail
cd "$(dirname "$0")/.."

DIST=".build/dist"
mkdir -p "$DIST"
cat > "$DIST/ExportOptions.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>developer-id</string>
<key>teamID</key><string>3DZ9GRBWYR</string>
<key>signingStyle</key><string>automatic</string>
</dict></plist>
EOF

rm -rf "$DIST/Desktop.xcarchive" "$DIST/export"
xcodebuild -project GlassMusic.xcodeproj -scheme "GlassMusic" -configuration Release \
  -derivedDataPath .build-xcode -archivePath "$DIST/Desktop.xcarchive" -allowProvisioningUpdates archive -quiet
xcodebuild -exportArchive -archivePath "$DIST/Desktop.xcarchive" -exportOptionsPlist "$DIST/ExportOptions.plist" \
  -exportPath "$DIST/export" -allowProvisioningUpdates -quiet

APP="$DIST/export/GlassMusic.app"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist" 2>/dev/null || echo "1.0")
OUT_DIR=".build/dmg"
STAGE="$OUT_DIR/stage"
DMG="$OUT_DIR/GlassMusic-$VERSION.dmg"

rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "GlassMusic" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null 2>&1
rm -rf "$STAGE"
codesign --sign "Developer ID Application" --timestamp "$DMG"

if [[ "${1:-}" == "--notarize" ]]; then
  xcrun notarytool submit "$DMG" --keychain-profile glassmusic-notary --wait
  xcrun stapler staple "$DMG"
  spctl -a -t open --context context:primary-signature -v "$DMG"
fi
echo "Created $DMG"
