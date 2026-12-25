#!/usr/bin/env bash
# Puts an app on the website. Each one is checked first, so people never get a blocked or test copy.
#
#   ./publish.sh mac [file.dmg]
#   ./publish.sh android [file.apk]
#   ./publish.sh iphone https://testflight.apple.com/join/...
#
# Then put the site online: vercel deploy --prod
set -euo pipefail
cd "$(dirname "$0")"
OUT="$HOME/Developer/Dowse-Release"
stop() { echo "Not published: $1" >&2; exit 1; }
newest() { ls -t "$OUT"/$1 2>/dev/null | grep -v TEST | head -1 || true; }

set_link() { # name, link
  KEY="$1" LINK="$2" perl -0pi -e 's/(\n    $ENV{KEY}: )\x27[^\x27]*\x27/$1\x27$ENV{LINK}\x27/' site.js
  grep -qF "    $1: '$2'" site.js || stop "the link could not be written to site.js"
  echo "Ready: $1 now leads to $2. Put it online with: vercel deploy --prod"
}
add_file() { # name, file, pattern of older copies
  mkdir -p download
  find download -name "$3" -delete
  cp "$2" "download/$(basename "$2")"
  set_link "$1" "download/$(basename "$2")"
}

case "${1:-}" in
  mac)
    FILE="${2:-$(newest 'Dowse-*.dmg')}"
    [ -f "$FILE" ] || stop "no DMG found. Make one with scripts/release-notarize.sh release."
    xcrun stapler validate -q "$FILE" || stop "Apple has not approved this DMG, so other Macs would block it."
    spctl --assess --type open --context context:primary-signature "$FILE" || stop "macOS does not accept this DMG."
    add_file mac "$FILE" '*.dmg' ;;
  android)
    FILE="${2:-$(newest 'Dowse-*.apk')}"
    [ -f "$FILE" ] || stop "no APK found. Make one with scripts/release-android.sh release."
    export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@17}"
    SIGNER="$("${ANDROID_HOME:-$HOME/Library/Android/sdk}/build-tools/35.0.0/apksigner" verify --print-certs "$FILE")" || stop "this APK is not signed."
    case "$SIGNER" in *"Android Debug"*) stop "this APK is a test copy. Updates could not be installed over it." ;; esac
    add_file android "$FILE" '*.apk' ;;
  iphone)
    case "${2:-}" in https://testflight.apple.com/join/?*) ;; *) stop "give the public TestFlight link." ;; esac
    [[ "$2" =~ ^https://testflight.apple.com/join/[A-Za-z0-9]+$ ]] || stop "that link does not look right."
    set_link iphone "$2" ;;
  *) echo "Use: $0 mac | android | iphone <link>" >&2; exit 1 ;;
esac
