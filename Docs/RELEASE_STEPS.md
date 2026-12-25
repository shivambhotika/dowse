# Dowse v1 Release Steps (User-Only Actions)

These steps require your Apple Developer account, certificates, passwords, Play Console key, or physical devices.

1. **Paid Apple Developer Account:** Ensure your team (`24Z2B23848`) is active at https://developer.apple.com/account.
2. **Developer ID Application Certificate:** Create and install a `Developer ID Application` certificate in Keychain Access on this Mac.
3. **Save Notarization Profile:** Run once in Terminal:
   ```bash
   xcrun notarytool store-credentials "dowse-notary" \
     --apple-id "<you@example.com>" --team-id "24Z2B23848" --password "<app-specific-password>"
   ```
4. **Make the Mac DMG:** Try it first with `./scripts/release-notarize.sh test`. That DMG is only for this Mac. For the one people download, commit everything, then:
   ```bash
   IDENTITY="Developer ID Application: Your Name (24Z2B23848)" \
     PROFILE="dowse-notary" \
     ./scripts/release-notarize.sh release
   ```
   The script builds `Dowse.app` from nothing each time. It stops if a picture, the icon, or the signature is missing.
5. **iPhone App Group & Shared Keychain:** In Apple Developer Identifiers, register App Group `group.com.dowsemac.companion` and attach it (plus the shared Keychain group) to both `DowseMobile` and `DowseShare` once the Share Extension target is enabled.
6. **Physical Device Testing:**
   - Install `DowseMobile` on your real iPhone and test pairing (QR + manual), Search filters, Ask, Share Extension, Vault Face ID, and offline/Mac-asleep behavior.
   - Install the Android release APK on a real Android phone and test pairing, Search filters, Ask, Share sheet, Vault biometric lock, and back navigation.
7. **Google Play Signing Key:** Generate your Android upload keystore (`keytool -genkeypair`), store it safely outside Git, and configure release signing before uploading to Google Play Console.
8. **GitHub PR / Release:** When ready, push branch `v1` and open a PR to `main` (nothing has been pushed or merged automatically).
