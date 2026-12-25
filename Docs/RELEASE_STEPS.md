# How to release Dowse

Last used for Mac 1.1.0 on 2026-12-26. The one-time account steps below are done. Project background: [AGENTS.md](../AGENTS.md).

The scripts do the work. The steps marked **You** need your Apple account, so only you can do them. Never put a password in a chat or a file.

## Once: set up the Apple account

1. **You:** join the Apple Developer Program at https://developer.apple.com/programs (99 USD a year). One membership covers the Mac app and TestFlight.
2. **You:** open Xcode, then Settings, then Accounts, and sign in.
3. **You:** in the same place choose your team, then Manage Certificates, then +, then **Developer ID Application**.
4. **You:** at https://account.apple.com, under Sign-In and Security, make an app-specific password. Then run this in Terminal and type it when asked:

   ```bash
   xcrun notarytool store-credentials "dowse-notary"
   ```

   Press Return when it asks for a key file. Give your Apple ID, the password you just made and your team ID.

## Mac

1. Raise the version in `scripts/release-notarize.sh` (`VERSION`), `project.yml` and `DowseMCP/main.swift`.
2. Run all tests on both chip types ([AGENTS.md](../AGENTS.md), section 7), then commit. The script refuses to run with uncommitted changes.
3. Check there is at least 3 GB free: `df -h /System/Volumes/Data`.
4. Build it. Allow Terminal to control Finder if macOS asks, because Finder arranges the DMG window.

```bash
RELEASE_DIR="$HOME/Developer/Dowse-Release/final" IDENTITY="Developer ID Application: Your Name (TEAMID)" ./scripts/release-notarize.sh release
```

`security find-identity -v -p codesigning` shows the exact name. The script builds the app for Apple chips and for Intel, joins them into one, has Apple check it and makes `Dowse-<version>.dmg`. To try it on this Mac only, use `./scripts/release-notarize.sh test`.

Before you publish, open the DMG and check the app inside:

```bash
lipo -archs /Volumes/Dowse/Dowse.app/Contents/MacOS/Dowse
```

```bash
spctl --assess --type execute --verbose /Volumes/Dowse/Dowse.app
```

The first must say `x86_64 arm64`. The second must say `accepted` and `Notarized Developer ID`.

Put it on the website, from the website folder (`~/Developer/local-mac-brain/website`). Always give the full path, because an old DMG that Apple did not approve is also in `~/Developer/Dowse-Release`:

```bash
./publish.sh mac "$HOME/Developer/Dowse-Release/final/Dowse-1.1.0.dmg"
```

```bash
vercel deploy --prod
```

Then download it from the site, compare `shasum -a 256` with the original, and open it on another Mac.

To go back to an older version, publish its DMG the same way. Every approved DMG stays in `final/`.

## iPhone

1. **You:** at https://appstoreconnect.apple.com make a new app: iOS, the name from `Companion/store/STORE_TEXT.md`, bundle ID `com.dowsemac.mobile`.
2. Send the app. If your team is not `24Z2B23848`, change it first in `Companion/iOS/project.yml` and `scripts/release-iphone.sh`.

   ```bash
   ./scripts/release-iphone.sh upload
   ```

3. **You:** in TestFlight, fill in the text from `Companion/store/STORE_TEXT.md`, make an External Testing group, add the build and send it to Apple for review.
4. **You:** once it is approved, turn on the group's public link. Then, from the website folder: `./publish.sh iphone <link>` and `vercel deploy --prod`.

A TestFlight build stops working after 90 days, so send a new one before that.

## Android

1. Once: `./scripts/release-android.sh key`. Keep a copy of the key and its password somewhere safe. Without them you cannot update the app.
2. `./scripts/release-android.sh release`
3. Try the APK on a real Android phone.
4. From the website folder: `./publish.sh android` and `vercel deploy --prod`.

## Try on real phones before you share

Connect with the code, search with a filter, ask a question, open a file, save to the Vault and open it with no internet.

## Not in 1.0.0 or 1.1.0

Sending files from a phone to the Mac (Share to Dowse), better names for files, and glass folders in Library.
