#!/usr/bin/env bash
# Usage: ./Scripts/build-app.sh [desktop|appstore] [release|debug]
#   desktop  (default): YouTube Music + Apple Music + FFmpeg.
#   appstore          : no YouTube, no GPL FFmpeg. For Mac App Store (final upload via Xcode).
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

EDITION="${1:-desktop}"
CONF="${2:-release}"
APP_NAME="GlassMusic"

case "$EDITION" in
  desktop|friends)
    export GLASSMUSIC_APP_STORE=0
    SCRATCH="$ROOT/.build"
    BUILD_DIR="$ROOT/.build/app"
    BUNDLE_NAME="GlassMusic"
    BUNDLE_ID="com.glassmusic.app.friends"
    ;;
  appstore)
    export GLASSMUSIC_APP_STORE=1
    SCRATCH="$ROOT/.build-appstore"
    BUILD_DIR="$ROOT/.build-appstore/app"
    BUNDLE_NAME="GlassMusic"
    BUNDLE_ID="com.glassmusic.app"
    ;;
  *)
    echo "Unknown edition '$EDITION' (use desktop or appstore)" >&2
    exit 1
    ;;
esac
APP_BUNDLE="$BUILD_DIR/$BUNDLE_NAME.app"

echo "Building $BUNDLE_NAME [$EDITION] ($CONF)..."
swift build -c "$CONF" --scratch-path "$SCRATCH"

BIN_PATH=$(swift build -c "$CONF" --scratch-path "$SCRATCH" --show-bin-path)
EXEC_PATH="$BIN_PATH/$APP_NAME"

if [[ ! -f "$EXEC_PATH" ]]; then
  echo "ERROR: Built executable not found at $EXEC_PATH" >&2
  exit 1
fi

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources" "$APP_BUNDLE/Contents/Frameworks"

cp "$EXEC_PATH" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP_BUNDLE/Contents/MacOS/$APP_NAME" 2>/dev/null || true

for fw in "$BIN_PATH"/*.framework "$BIN_PATH"/PackageFrameworks/*.framework; do
  if [[ -d "$fw" ]]; then
    cp -R "$fw" "$APP_BUNDLE/Contents/Frameworks/"
  fi
done
cp "$ROOT/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleExecutable $APP_NAME" -c "Delete :GMAppGroupIdentifier" -c "Set :CFBundleIdentifier $BUNDLE_ID" -c "Set :CFBundleName $BUNDLE_NAME" -c "Set :CFBundleDisplayName $BUNDLE_NAME" "$APP_BUNDLE/Contents/Info.plist"
cp "$ROOT/PrivacyInfo.xcprivacy" "$APP_BUNDLE/Contents/Resources/PrivacyInfo.xcprivacy"

# The Icon Composer file carries the light, dark and tinted looks. The .icns is the fallback without Xcode.
if ! xcrun actool "$ROOT/Xcode/AppIcon.icon" --compile "$APP_BUNDLE/Contents/Resources" --platform macosx --minimum-deployment-target 26.0 \
    --app-icon AppIcon --output-partial-info-plist "$(mktemp)" >/dev/null 2>&1; then
  cp "$ROOT/Sources/GlassMusic/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

if [[ -d "$BIN_PATH/${APP_NAME}_${APP_NAME}.bundle" ]]; then
  cp -R "$BIN_PATH/${APP_NAME}_${APP_NAME}.bundle" "$APP_BUNDLE/Contents/Resources/"
fi

WIDGET_SRC="$ROOT/Sources/GlassMusicWidget/GlassMusicWidget.swift"
WIDGET_PLIST="$ROOT/Sources/GlassMusicWidget/Info.plist"
WIDGET_APPEX="$APP_BUNDLE/Contents/PlugIns/GlassMusicWidget.appex"
if [[ -f "$WIDGET_SRC" && -f "$WIDGET_PLIST" ]]; then
  echo "Building GlassMusicWidget.appex..."
  mkdir -p "$WIDGET_APPEX/Contents/MacOS"
  SDK_PATH=$(xcrun --show-sdk-path)
  swiftc -O -swift-version 6 \
    -sdk "$SDK_PATH" \
    -target arm64-apple-macos26.0 \
    -parse-as-library \
    -application-extension \
    -framework WidgetKit -framework SwiftUI -framework AppIntents \
    -Xlinker -e -Xlinker _NSExtensionMain \
    "$WIDGET_SRC" \
    -o "$WIDGET_APPEX/Contents/MacOS/GlassMusicWidget"
  cp "$WIDGET_PLIST" "$WIDGET_APPEX/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleExecutable GlassMusicWidget" -c "Delete :GMAppGroupIdentifier" -c "Set :CFBundleIdentifier $BUNDLE_ID.widget" "$WIDGET_APPEX/Contents/Info.plist"
  codesign --force --sign - "$WIDGET_APPEX"
fi

if [[ -f "$ROOT/GlassMusic.entitlements" ]]; then
  codesign --force --deep --sign - --entitlements "$ROOT/GlassMusic.entitlements" "$APP_BUNDLE"
else
  codesign --force --deep --sign - "$APP_BUNDLE"
fi

echo "Built $APP_BUNDLE"
