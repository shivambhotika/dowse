#!/usr/bin/env bash
# Builds the iPhone app and sends it to TestFlight.
#
# First, once: sign in to your Apple account in Xcode (Settings, Accounts) and make
# the app "Dowse" with the bundle ID com.dowsemac.mobile at https://appstoreconnect.apple.com.
#
#   ./scripts/release-iphone.sh upload   builds, signs and sends it
#   ./scripts/release-iphone.sh check    builds only, needs no Apple account
#
# Each upload needs a new build number. Default: the number of commits.
set -euo pipefail
cd "$(dirname "$0")/.."
MODE="${1:-}"
case "$MODE" in upload|check) ;; *) echo "Use: $0 upload | check" >&2; exit 1 ;; esac
BUILD="${BUILD:-$(git rev-list --count HEAD)}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/dowse-iphone.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
XCODEGEN="$(command -v xcodegen || echo /opt/homebrew/bin/xcodegen)"

if [ "$MODE" = upload ] && [ -n "$(git status --porcelain)" ]; then
  echo "Commit your changes first, so the app matches a commit." >&2; exit 1
fi
# Work on a copy, so the build number does not change your files.
mkdir -p "$WORK/repo/Companion"
cp -R DesignSystem "$WORK/repo/"
rsync -a --exclude build --exclude .build --exclude '*.xcodeproj' Companion/iOS "$WORK/repo/Companion/"
cd "$WORK/repo/Companion/iOS"
sed -i '' "s/CFBundleVersion: \"1\"/CFBundleVersion: \"$BUILD\"/" project.yml
"$XCODEGEN" generate --quiet

SIGN=(-allowProvisioningUpdates)
[ "$MODE" = upload ] || SIGN=(CODE_SIGNING_ALLOWED=NO)
xcodebuild -quiet -project DowseMobile.xcodeproj -scheme DowseMobile -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath "$WORK/build" -archivePath "$WORK/Dowse.xcarchive" \
  COMPILER_INDEX_STORE_ENABLE=NO "${SIGN[@]}" archive
PLIST="$WORK/Dowse.xcarchive/Products/Applications/DowseMobile.app/Info.plist"
echo "Built version $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST") ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST"))"
[ "$MODE" = upload ] || exit 0

cat > "$WORK/export.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>upload</string>
<key>signingStyle</key><string>automatic</string>
<key>teamID</key><string>24Z2B23848</string>
</dict></plist>
P
xcodebuild -exportArchive -archivePath "$WORK/Dowse.xcarchive" -exportOptionsPlist "$WORK/export.plist" \
  -exportPath "$WORK/out" -allowProvisioningUpdates
echo "Sent. It shows in TestFlight after Apple has processed it."
