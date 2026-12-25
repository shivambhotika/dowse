# How to release Dowse 1.0.0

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

```bash
IDENTITY="Developer ID Application: Your Name (TEAMID)" ./scripts/release-notarize.sh release
```

It builds the app, has Apple check it and makes the DMG in `~/Developer/Dowse-Release`. To try it on this Mac only, use `./scripts/release-notarize.sh test`.

Put it on the website, from the website folder:

```bash
./publish.sh mac
```

```bash
vercel deploy --prod
```

Then download it from the site on another Mac and open it.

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

## Not in 1.0.0

Sending files from a phone to the Mac (Share to Dowse), better names for files, and glass folders in Library.
