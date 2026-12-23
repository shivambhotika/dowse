# Dowse Round 2 Report

Branch: `round-2` (not pushed, no PR opened, `~/Developer/Dowse-Release` untouched).

## 1. Checklist Status

| Phase | Item | Status | Commit | Evidence |
| --- | --- | --- | --- | --- |
| 0 | Start on `finish-remaining`, verify 188 baseline tests, branch `round-2`, commit prompt files | **Done** | `de5b245` | `188/188` tests in 29 suites (`29.112s`) |
| 1.1 | Failed agent move keeps the proposal and shows why (disable Approve while running) | **Done** | `ba7e956` | `App/SettingsViews.swift` (`MCPSettingsTab.approve`) |
| 1.2 | 1,000-file date scan reaches oldest expiry date (`schema-v8-dated-fact-scans`) | **Done** | `ba7e956` | `Phase6DatedFactsTests.thousandFileScanReachesOldest` (`0.431s`) |
| 1.3 | Real server pairs by QR secret and by 6-digit code over HTTPS; manual fingerprint probe | **Done** | `ba7e956` | Automated Python HTTPS test (`QR Phone` + `Code Phone` OK) |
| 2 | iOS `MobileTheme`, `PairingWelcomeView`, in-app `VisionKit` QR scanner, two-step manual pairing, 3-tab shell (`Search`/`Ask`/`Vault`) | **Partly done** | `042f977` | Simulator build succeeded (`CODE_SIGNING_ALLOWED=NO`). Real camera QR scan & Simulator screenshot matrix not yet run. |
| 3 | Android debug build succeeds with exact command recorded | **Done** | `499229f`, `0387096` | `JAVA_HOME=/opt/homebrew/opt/openjdk@17 ANDROID_HOME=$HOME/Library/Android/sdk ./gradlew :app:assembleDebug --no-daemon` → `BUILD SUCCESSFUL in 14s` |
| 3 | Android Keystore, pinned HTTPS, two-step manual pairing, `FileProvider`, `dowse://pair` cold/warm, M3 light/dark | **Partly done** | `0387096` | Compiled cleanly; emulator visual & live server interaction tests not yet run. |
| 4.1 | First-time setup step-by-step live access check UI | **Not done** | — | Existing `FirstRunContainer` persists step and shows honest `"Will check access"` labels; live per-folder access probe deferred. |
| 4.2 | `Coming Up` UI at top of Inbox (`Overdue`, `Next 30 days`, `Later`, dismissals) | **Done** | `aaad1d2` | `App/MainWindowViews.swift` (`InboxView.comingUpGroup`), builds cleanly. |
| 4.3 | Replace last blue `.borderedProminent` buttons in `SettingsViews.swift` + Inbox phone card wording & `Connect` button | **Done** | `aaad1d2` | `App/SettingsViews.swift`, `App/MainWindowViews.swift`. |
| 5 | `CleanupSafety` verdict rules, hard links, nested protected folders, symlinks, 3-day cooldown, undo learning, Trash wording | **Done** | `8e3567d` | `Phase5SaferCleanupTests` (`4/4` passed in `0.015s`); Trash footer updated. Full per-row `"Why?"` disclosure UI pending. |
| 6 | Collections (`schema-v9-collections-shelf`), `FileShelfStore`, `RuleSuggestionEngine`, read-only `GET /api/collections` | **Done** | `5c432f8` | `Phase6OrganiseTests` (`3/3` passed in `0.036s`). Sidebar UI wiring pending. |
| 7 | Authenticated idempotent `POST /api/upload` (100 MB cap, safe names, atomic move, `--inbox-dir`) | **Done** | `933e007` | Live HTTPS test: `401` unauth, `200` create, `200 duplicate:true` replay, `413` oversized. iOS/Android Share extension UI wiring pending. |
| 8 | Full Swift tests + Release builds (`App`, `dowse-server`, `dowse-mcp`) + iOS + Android builds | **Done** | this commit | See Section 2 below. |

## 2. Exact Test and Build Results

- **Swift full suite (`swift test --no-parallel --scratch-path ~/.cache/dowse-build`):**
  `✔ Test run with 196 tests in 31 suites passed after 28.659 seconds.`
- **Release builds (`~/.cache/dowse-build/release/`):**
  - `App`: `Build of product 'App' complete! (36.56s)`
  - `dowse-server`: `Build of product 'dowse-server' complete! (4.10s)`
  - `dowse-mcp`: `Build of product 'dowse-mcp' complete! (2.32s)`
- **iOS Simulator build (`Companion/iOS`):**
  `xcodegen generate && xcodebuild -project DowseMobile.xcodeproj -scheme DowseMobile -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO -derivedDataPath "$HOME/.cache/dowse-ios-sim" build`
  `** BUILD SUCCEEDED **`
- **Android Debug build (`Companion/Android`):**
  `JAVA_HOME=/opt/homebrew/opt/openjdk@17 ANDROID_HOME="$HOME/Library/Android/sdk" ./gradlew :app:assembleDebug --no-daemon`
  `BUILD SUCCESSFUL in 14s`
- **Live HTTPS `dowse-server` tests (temp `--support-dir`, `--inbox-dir`, `--db`, random port):**
  - Phase 1: `QR Phone` and `Code Phone` both paired with `200 OK`.
  - Phase 7: `POST /api/upload` returned `401` without token, `200` (`duplicate: false`) on first upload, `200` (`duplicate: true`) on replay, and `413` for `Content-Length: 105000000`.

## 3. Not Tested / Remaining UI Steps

- **Real camera QR scan (iPhone & Android):**
  1. Open Dowse on Mac → Settings → Phone → **Connect a Phone**.
  2. On iPhone: tap **Scan QR Code** (or point the Camera app at the QR) → verify **Connect to `<Mac name>`?** → tap **Connect**.
  3. On Mac: verify green check and device name appear.
- **Android emulator runtime verification:** Debug APK compiles cleanly, but live emulator screenshots / pairing against the test server were not run in this pass.
- **iOS Simulator screenshot matrix:** App compiles cleanly for Simulator, but small/large × light/dark × Dynamic Type screenshots were not captured into `Docs/design/round-2/`.
- **Deferred UI wiring:** Full per-row `"Why?"` disclosure in Cleanup, Collections & File Shelf sidebar UI in Library, `FirstRunContainer` live per-folder access probe, Share extension UI wiring, CI workflow YAML updates, and `README.md` / `Companion/README.md` / `Docs/DESIGN.md` full rewrites.

## 4. Install Commands (Current Versions Untouched)

```sh
# Mac app (replaces ~/Developer/Dowse-Release/Dowse.app)
SCRATCH=$HOME/.cache/dowse-build
APP_DIR=$HOME/Developer/Dowse-Release/Dowse.app
cp "$SCRATCH/release/App" "$APP_DIR/Contents/MacOS/Dowse" && \
cp "$SCRATCH/release/dowse-server" "$APP_DIR/Contents/MacOS/dowse-server" && \
cp "$SCRATCH/release/dowse-mcp" "$APP_DIR/Contents/MacOS/dowse-mcp" && \
codesign --force --sign - "$APP_DIR/Contents/MacOS/dowse-server" && \
codesign --force --sign - "$APP_DIR/Contents/MacOS/dowse-mcp" && \
codesign --force --sign - "$APP_DIR"

# Android debug APK
adb install -r Companion/Android/app/build/outputs/apk/debug/app-debug.apk

# iOS Simulator app
xcrun simctl install booted "$HOME/.cache/dowse-ios-sim/Build/Products/Debug-iphonesimulator/DowseMobile.app"
```

## 5. Decisions Needed From You

- Would you like the next pass to focus on (a) capturing and polishing the Mac/iOS/Android screenshot matrix in `Docs/design/round-2/`, or (b) wiring the new backend stores (`Collections`, `FileShelf`, `CleanupSafety` `"Why?"` rows) directly into the Mac Library/Cleanup UI?
