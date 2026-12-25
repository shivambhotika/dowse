#!/usr/bin/env bash
# Builds Dowse.app from nothing and puts it in a DMG with an Applications shortcut.
#
# Try it on this Mac (no Apple account needed, not for sharing):
#   ./scripts/release-notarize.sh test
#
# Make the DMG people can download:
#   IDENTITY="Developer ID Application: Your Name (TEAMID)" PROFILE="dowse-notary" \
#     ./scripts/release-notarize.sh release
#   Needs a "Developer ID Application" certificate and, once:
#     xcrun notarytool store-credentials "dowse-notary" --apple-id "<you>" --team-id "<TEAMID>"
#
# Optional: VERSION, BUILD, SCRATCH, RELEASE_DIR, CONFIG (debug works only with "test").
set -euo pipefail
cd "$(dirname "$0")/.."

MODE="${1:-release}"
VERSION="${VERSION:-1.1.1}"
BUILD="${BUILD:-$(git rev-list --count HEAD)}"
SCRATCH="${SCRATCH:-$HOME/.cache/dowse-build}"
RELEASE_DIR="${RELEASE_DIR:-$HOME/Developer/Dowse-Release}"
CONFIG="${CONFIG:-release}"
PROFILE="${PROFILE:-dowse-notary}"

case "$MODE" in
  test)
    IDENTITY="-"; SIGN=(--force --options runtime --sign -)
    DMG="$RELEASE_DIR/Dowse-$VERSION-TEST-not-for-sharing.dmg" ;;
  release)
    IDENTITY="${IDENTITY:?Set IDENTITY to your Developer ID Application certificate name}"
    case "$IDENTITY" in "Developer ID Application:"*) ;; *)
      echo "IDENTITY must be a \"Developer ID Application\" certificate. Any other kind is blocked on other Macs." >&2; exit 1 ;;
    esac
    [ "$CONFIG" = release ] || { echo "A release needs CONFIG=release." >&2; exit 1; }
    [ -z "$(git status --porcelain)" ] || { echo "Commit your changes first, so the DMG matches a commit." >&2; exit 1; }
    SIGN=(--force --options runtime --timestamp --sign "$IDENTITY")
    DMG="$RELEASE_DIR/Dowse-$VERSION.dmg" ;;
  *) echo "Use: $0 test | release" >&2; exit 1 ;;
esac

WORK="$(mktemp -d "${TMPDIR:-/tmp}/dowse-dmg.XXXXXX")"
MOUNT=""
cleanup() {
  [ -z "$MOUNT" ] || hdiutil detach "$MOUNT" -quiet || true
  rm -rf "$WORK"
}
trap cleanup EXIT

STAGE="$WORK/stage"
APP="$STAGE/Dowse.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$RELEASE_DIR"

echo "==> Building universal binaries ($CONFIG: arm64 + x86_64)"
SCRATCH_ARM="$SCRATCH-arm64"
SCRATCH_X86="$SCRATCH-x86_64"
for product in App dowse-mcp dowse-server; do
  swift build -c "$CONFIG" --arch arm64 --scratch-path "$SCRATCH_ARM" --product "$product"
  swift build -c "$CONFIG" --arch x86_64 --scratch-path "$SCRATCH_X86" --product "$product"
done
BIN_ARM="$(swift build -c "$CONFIG" --arch arm64 --scratch-path "$SCRATCH_ARM" --show-bin-path)"
BIN_X86="$(swift build -c "$CONFIG" --arch x86_64 --scratch-path "$SCRATCH_X86" --show-bin-path)"

echo "==> Joining arm64 and x86_64 with lipo"
lipo -create "$BIN_ARM/App" "$BIN_X86/App" -output "$APP/Contents/MacOS/Dowse"
lipo -create "$BIN_ARM/dowse-mcp" "$BIN_X86/dowse-mcp" -output "$APP/Contents/MacOS/dowse-mcp"
lipo -create "$BIN_ARM/dowse-server" "$BIN_X86/dowse-server" -output "$APP/Contents/MacOS/dowse-server"
for bin in Dowse dowse-mcp dowse-server; do
  ARCHS="$(lipo -archs "$APP/Contents/MacOS/$bin")"
  echo "   $bin: $ARCHS"
  case " $ARCHS " in *" arm64 "*) ;; *) echo "$bin is missing arm64" >&2; exit 1 ;; esac
  case " $ARCHS " in *" x86_64 "*) ;; *) echo "$bin is missing x86_64" >&2; exit 1 ;; esac
done
# Removes local names and folder paths from the programs.
strip -S -x "$APP/Contents/MacOS/"*

echo "==> Adding details, icons and pictures"
PLIST="$APP/Contents/Info.plist"
cp Xcode/Info.plist "$PLIST"
set_plist() { /usr/libexec/PlistBuddy -c "Set :$1 $2" "$PLIST"; }
set_plist CFBundleDevelopmentRegion en
set_plist CFBundleExecutable Dowse
set_plist CFBundleShortVersionString "$VERSION"
set_plist CFBundleVersion "$BUILD"
ICONS="Xcode/Assets.xcassets"
xcrun actool "$ICONS" --compile "$APP/Contents/Resources" --platform macosx \
  --minimum-deployment-target 15.0 --app-icon AppIcon \
  --output-partial-info-plist "$WORK/partial.plist" > "$WORK/actool.log" || { cat "$WORK/actool.log" >&2; exit 1; }
mkdir "$WORK/AppIcon.iconset"
for size in 16 32 128 256 512; do
  cp "$ICONS/AppIcon.appiconset/icon_$size.png" "$WORK/AppIcon.iconset/icon_${size}x${size}.png"
  cp "$ICONS/AppIcon.appiconset/icon_$((size * 2)).png" "$WORK/AppIcon.iconset/icon_${size}x${size}@2x.png"
done
iconutil -c icns "$WORK/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
for needed in Assets.car AppIcon.icns; do
  [ -s "$APP/Contents/Resources/$needed" ] || { echo "$needed is missing" >&2; exit 1; }
done
/usr/libexec/PlistBuddy -c "Print :CFBundleIconName" "$PLIST" > /dev/null || { echo "Info.plist does not name the icon" >&2; exit 1; }
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"

echo "==> Signing"
# The two helper programs first, the app last. The app's signature covers them.
for helper in dowse-mcp dowse-server; do
  codesign "${SIGN[@]}" --identifier "com.dowsemac.$helper" "$APP/Contents/MacOS/$helper"
done
codesign "${SIGN[@]}" "$APP"
codesign --verify --deep --strict "$APP"

notarize() { xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait; }
if [ "$MODE" = release ]; then
  echo "==> Sending the app to Apple to check"
  ditto -c -k --keepParent "$APP" "$WORK/Dowse.zip"
  notarize "$WORK/Dowse.zip"
  # Stapled to the app too, so it opens without internet after it leaves the DMG.
  xcrun stapler staple "$APP"
fi

echo "==> Making the DMG"
ln -s /Applications "$STAGE/Applications"
mkdir "$STAGE/.background"
tiffutil -cathidpicheck Docs/brand/installer-background.png Docs/brand/installer-background@2x.png \
  -out "$STAGE/.background/background.tiff" 2> /dev/null
hdiutil create -quiet -volname "Dowse" -srcfolder "$STAGE" -fs HFS+ -format UDRW "$WORK/rw.dmg"
MOUNT="$WORK/mount"
mkdir "$MOUNT"
hdiutil attach -quiet -nobrowse -mountpoint "$MOUNT" "$WORK/rw.dmg"
# Finder places the icons. If macOS does not allow it, the DMG still works without the picture.
if ! osascript - "$MOUNT" <<'OSA'
on run argv
  set theFolder to POSIX file (item 1 of argv) as alias
  tell application "Finder"
    open theFolder
    set theWindow to container window of theFolder
    set current view of theWindow to icon view
    set toolbar visible of theWindow to false
    set statusbar visible of theWindow to false
    set bounds of theWindow to {200, 160, 800, 588}
    set theOptions to icon view options of theWindow
    set arrangement of theOptions to not arranged
    set icon size of theOptions to 112
    set background picture of theOptions to file ".background:background.tiff" of theFolder
    set position of item "Dowse.app" of theFolder to {150, 190}
    set position of item "Applications" of theFolder to {450, 190}
    update theFolder without registering applications
    delay 1
    close theWindow
  end tell
end run
OSA
then
  echo "   Finder could not arrange the window. The DMG will look plain."
  [ "$MODE" = test ] || { echo "Allow Terminal to control Finder in System Settings, then run this again." >&2; exit 1; }
fi
sync
hdiutil detach "$MOUNT" -quiet
MOUNT=""
rm -f "$DMG"
hdiutil convert -quiet "$WORK/rw.dmg" -format ULFO -o "$DMG"

if [ "$MODE" = release ]; then
  codesign --force --timestamp --sign "$IDENTITY" "$DMG"
  echo "==> Sending the DMG to Apple to check"
  notarize "$DMG"
  xcrun stapler staple "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose "$DMG"
fi

echo "==> Done: $DMG"
shasum -a 256 "$DMG"
