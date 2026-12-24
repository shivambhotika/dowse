#!/usr/bin/env bash
# Production release script for Dowse macOS (Apple Silicon arm64).
# Requires:
#   1. A "Developer ID Application" certificate installed in your Keychain
#   2. A stored notarytool profile:
#        xcrun notarytool store-credentials "dowse-notary" \
#          --apple-id "<you@example.com>" --team-id "<TEAM_ID>" --password "<app-specific-password>"
#
# Usage:
#   IDENTITY="Developer ID Application: Your Name (TEAMID)" PROFILE="dowse-notary" ./scripts/release-notarize.sh
set -euo pipefail

IDENTITY="${IDENTITY:?Set IDENTITY to your Developer ID Application cert name}"
PROFILE="${PROFILE:-dowse-notary}"
SCRATCH="${SCRATCH:-$HOME/.cache/dowse-build}"
RELEASE_DIR="${RELEASE_DIR:-$HOME/Developer/Dowse-Release}"
APP_DIR="$RELEASE_DIR/Dowse.app"
DMG_PATH="$RELEASE_DIR/Dowse-1.0.0-arm64.dmg"

echo "==> Building Release arm64..."
swift build -c release --scratch-path "$SCRATCH"

echo "==> Packaging binaries into $APP_DIR..."
cp "$SCRATCH/release/App" "$APP_DIR/Contents/MacOS/Dowse"
cp "$SCRATCH/release/dowse-mcp" "$APP_DIR/Contents/MacOS/dowse-mcp"
cp "$SCRATCH/release/dowse-server" "$APP_DIR/Contents/MacOS/dowse-server"
chmod +x "$APP_DIR/Contents/MacOS/Dowse" "$APP_DIR/Contents/MacOS/dowse-mcp" "$APP_DIR/Contents/MacOS/dowse-server"

echo "==> Compiling asset catalog (Assets.car) and adding app/menu bar icons..."
ICONSET="$(mktemp -d)/AppIcon.iconset"
ICONS="Xcode/Assets.xcassets"
mkdir -p "$ICONSET" "$APP_DIR/Contents/Resources"
xcrun actool "$ICONS" \
  --compile "$APP_DIR/Contents/Resources" \
  --platform macosx \
  --minimum-deployment-target 15.0 \
  --app-icon AppIcon \
  --output-partial-info-plist "$(mktemp)"
for size in 16 32 128 256 512; do
  cp "$ICONS/AppIcon.appiconset/icon_$size.png" "$ICONSET/icon_${size}x${size}.png"
  cp "$ICONS/AppIcon.appiconset/icon_$((size * 2)).png" "$ICONSET/icon_${size}x${size}@2x.png"
done
iconutil -c icns "$ICONSET" -o "$APP_DIR/Contents/Resources/AppIcon.icns"
for suffix in "" "@2x" "@3x"; do
  cp "$ICONS/MenuBarGlyph.imageset/glyph18$suffix.png" "$APP_DIR/Contents/Resources/MenuBarGlyph$suffix.png"
done
if [ -f "Docs/brand/installer-background.png" ]; then
  mkdir -p "$APP_DIR/Contents/Resources/brand"
  cp "Docs/brand/installer-background.png" "$APP_DIR/Contents/Resources/brand/installer-background.png"
fi

echo "==> Signing with Hardened Runtime ($IDENTITY)..."
for bin in dowse-mcp dowse-server Dowse; do
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP_DIR/Contents/MacOS/$bin"
done
codesign --force --deep --options runtime --timestamp --sign "$IDENTITY" "$APP_DIR"
codesign --verify --deep --strict --verbose=2 "$APP_DIR"

echo "==> Creating DMG..."
rm -f "$DMG_PATH"
hdiutil create -volname "Dowse" -srcfolder "$APP_DIR" -ov -format UDZO "$DMG_PATH"
codesign --force --timestamp --sign "$IDENTITY" "$DMG_PATH"

echo "==> Submitting for Apple Notarization (profile: $PROFILE)..."
xcrun notarytool submit "$DMG_PATH" --keychain-profile "$PROFILE" --wait

echo "==> Stapling notarization ticket..."
xcrun stapler staple "$DMG_PATH"
xcrun stapler validate "$DMG_PATH"

echo "==> Done! Ready to ship: $DMG_PATH"
