#!/usr/bin/env bash
# Makes the Android app people can install, and the bundle Google Play wants.
#
#   ./scripts/release-android.sh key       once: makes the signing key
#   ./scripts/release-android.sh release   makes Dowse-<version>.apk and .aab
#   ./scripts/release-android.sh test      same app, signed for trying on this Mac's emulator only
#
# Every update must be signed with the same key. Lose it and people have to remove
# the app and install it again, so keep a copy somewhere safe.
# The key's password is kept in your Mac's Keychain as "Dowse Android signing".
set -euo pipefail
cd "$(dirname "$0")/.."

MODE="${1:-}"
KEY="${KEY:-$HOME/Developer/Dowse-Release/dowse-android.p12}"
OUT="${OUT:-$HOME/Developer/Dowse-Release}"
ITEM="Dowse Android signing"
export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@17}"
SDK="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
TOOLS="$SDK/build-tools/35.0.0"
password() { security find-generic-password -s "$ITEM" -w; }

case "$MODE" in
  key)
    [ ! -e "$KEY" ] || { echo "The key is already there: $KEY" >&2; exit 1; }
    mkdir -p "$(dirname "$KEY")"
    security add-generic-password -a "$USER" -s "$ITEM" -w "$(openssl rand -hex 24)"
    KEYPASS="$(password)" "$JAVA_HOME/bin/keytool" -genkeypair -storetype PKCS12 -keystore "$KEY" -alias dowse \
      -keyalg RSA -keysize 4096 -validity 10950 -dname "CN=Dowse" -storepass:env KEYPASS
    chmod 600 "$KEY"
    echo "Made $KEY. Copy it to a safe place, with its password from Keychain Access (\"$ITEM\")."
    exit 0 ;;
  release) [ -f "$KEY" ] || { echo "Run '$0 key' first." >&2; exit 1; } ;;
  test) KEY="$HOME/.android/debug.keystore" ;;
  *) echo "Use: $0 key | release | test" >&2; exit 1 ;;
esac

TASKS=(testDebugUnitTest assembleRelease)
[ "$MODE" = test ] || TASKS+=(bundleRelease)
(cd Companion/Android && ANDROID_HOME="$SDK" ./gradlew --no-daemon -q "${TASKS[@]}")
VERSION="$(sed -n 's/.*versionName = "\(.*\)".*/\1/p' Companion/Android/app/build.gradle.kts)"
BUILT=Companion/Android/app/build/outputs
mkdir -p "$OUT"

if [ "$MODE" = test ]; then
  APK="$OUT/Dowse-$VERSION-TEST-not-for-sharing.apk"; ALIAS=androiddebugkey; export KEYPASS=android
else
  APK="$OUT/Dowse-$VERSION.apk"; ALIAS=dowse; KEYPASS="$(password)"; export KEYPASS
fi
"$TOOLS/zipalign" -f -P 16 4 "$BUILT/apk/release/app-release-unsigned.apk" "$APK"
"$TOOLS/apksigner" sign --ks "$KEY" --ks-key-alias "$ALIAS" --ks-pass env:KEYPASS --v4-signing-enabled false "$APK"
"$TOOLS/apksigner" verify --print-certs "$APK" | grep 'SHA-256'
if [ "$MODE" = release ]; then
  cp "$BUILT/bundle/release/app-release.aab" "$OUT/Dowse-$VERSION.aab"
  "$JAVA_HOME/bin/jarsigner" -storetype PKCS12 -keystore "$KEY" -storepass:env KEYPASS "$OUT/Dowse-$VERSION.aab" dowse > /dev/null
fi
echo "Done: $APK"
shasum -a 256 "$APK"
