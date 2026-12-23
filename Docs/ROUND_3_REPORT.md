# Dowse Round 3 Report

Branch: `round-2` (not pushed, no PR opened, `~/Developer/Dowse-Release` untouched).

## Unfinished / Not Done Items

- **Phase 4.1 (First-time setup live access check UI):** `FirstRunContainer` still persists step and uses `"Will check access"` labels; live per-folder access probe with Open System Settings / Try Again / Skip was not implemented.
- **Phase 4.2 (Coming Up exact PDF page + highlight on Open, Remind Me Later):** `Coming Up` displays `Overdue`, `Next 30 days`, `Later`, with **Open**, **Not a Real Date**, and **Hide This Document**, but Open launches the file without jumping to the exact page/highlight, and **Remind Me Later** is pending.
- **Phase 5 & 6 (iOS/Android full screen rewrites & live Simulator/Emulator screenshot matrix):** Pairing flows, `MobileTheme`, Settings gear, friendly locations, `Keystore`, pinned HTTPS, `dowse://pair` real Connect button, and `FileProvider` are built and compile cleanly, but live Simulator/Emulator runtime walkthroughs and screenshot matrices were not captured.
- **Phase 6 (Android live CameraX + ZXing QR scanner):** `dowse://pair` deep links now really pair; in-app live camera scanning on Android is pending.
- **Phase 7 (Share extension UI wiring on iOS/Android & removing old iOS demo files):** `POST /api/upload` (authenticated, idempotent, 100 MB cap) is tested live on `dowse-server`; iOS/Android Share extension targets & UI wiring are pending.
- **Phase 8 (CI & docs):** `.github/workflows/ci.yml` updates and full rewrites of `README.md`, `Companion/README.md`, and `Docs/DESIGN.md` are pending.

## 1. Checklist Status

| Phase | Item | Status | How to reach it | Commit | Proof |
| --- | --- | --- | --- | --- | --- |
| 0 | Commit `HELIUM_PROMPT_3.md`, verify baseline tests, confirm `FixtureCapture.swift` uses temp dir | **Done** | Repo root | `733b37e` | `FixtureCapture.swift:591` uses `temporaryDirectory`; 196-test suite passes |
| 1.1 | iOS Scan button checks `isSupported` + requests `AVCaptureDevice` permission + Open Settings on denied | **Partly done** | iOS Welcome → **Scan QR Code** | `6310f28` | Builds cleanly for Simulator; real camera scan requires physical iPhone |
| 1.2 | iOS Settings opens from Search gear icon; Disconnect available | **Done** | iOS Search → gear icon | `6310f28` | Built for Simulator (`** BUILD SUCCEEDED **`) |
| 1.3 | Android `dowse://pair` dialog **Connect** really pairs via `pairWithSecret` | **Partly done** | Open `dowse://pair` link on Android | `6310f28` | Builds cleanly (`BUILD SUCCESSFUL in 10s`); emulator deep-link run pending |
| 1.4 | Mac Inbox **Connect** opens sheet with `PhonePairingView` | **Done** | Main window → Inbox → **Connect** | `6310f28` | Verified button rendered in `Docs/design/round-3/main-window-dark.png` & `main-window-light.png` |
| 1.5 | Mac MCP failed approvals show red error icon/text via `isErrorStatus` | **Done** | Settings → Agents → Approve | `6310f28` | `App/SettingsViews.swift` |
| 1.6 | `DatedFactStore.refreshAll` stops if a batch makes no progress | **Done** | Background after launch | `6310f28` | `Phase6DatedFactsTests` (`14/14` targeted run passed) |
| 1.7 | `GET /api/proactive` sends grouped `overdue`/`next30Days`/`later` + `friendlyLocation` | **Done** | Companion server API | `6310f28` | `DowseServer/CompanionServer.swift` |
| 2.1–2.4 | `LiveCleanupView` shows `CleanupSafety` verdicts + **Why?** disclosure; Select All skips `Keep`; Settings → Folders has Protected Folders, cooldown picker, Reset Suggestions, Run Setup Again, Copy Diagnostics | **Done** | Cleanup tab; Settings → Folders | `c92c816` | Wired in `App/` (verified by grep); `Phase5SaferCleanupTests` passed |
| 3.1–3.3 | `LibraryBrowserView` wires `CollectionStore` (+ New / Delete) & `FileShelfStore` (`N files on shelf`); `InboxView` wires `RuleSuggestionEngine`; server adds `GET /api/collections/items` | **Partly done** | Library toolbar; Inbox | `d96837f` | Wired in `App/` (verified by grep); `Phase6OrganiseTests` passed; `Library` screenshot & `shelf Move/Zip` Do-editor actions pending |
| 8 | All 5 stores referenced in `App/` + full Swift suite + Release builds + Mac screenshots | **Done** | — | this commit | See Section 2 below |

## 2. Exact Test and Build Results

- **Swift full suite (`swift test --no-parallel --scratch-path ~/.cache/dowse-build`):**
  `✔ Test run with 196 tests in 31 suites passed after 29.974 seconds.`
- **Release builds (`~/.cache/dowse-build/release/`):**
  - `App`: `Build of product 'App' complete! (32.51s)`
  - `dowse-server`: `Build of product 'dowse-server' complete! (4.46s)`
  - `dowse-mcp`: `Build of product 'dowse-mcp' complete! (1.65s)`
- **iOS Simulator build (`Companion/iOS`):** `** BUILD SUCCEEDED **` (`CODE_SIGNING_ALLOWED=NO`)
- **Android Debug build (`Companion/Android`):** `BUILD SUCCESSFUL in 10s`
- **Mac fixture screenshots (`Docs/design/round-3/`):** Captured `command-bar`, `action-panel`, `main-window`, `undo-sheet`, `first-run`, `settings-network` in both `dark` and `light`.

## 3. What Could Not Be Tested (Steps for Real Devices)

- **iPhone camera QR scan:** Open Dowse on Mac → Inbox → **Connect** → on iPhone tap **Scan QR Code** → verify **Connect to `<Mac name>`?** → tap **Connect**.
- **Android `dowse://pair` deep link:** Open Dowse on Mac → Settings → Phone → **Connect a Phone**, scan/open the `dowse://pair` link on Android, tap **Connect**.

## 4. Install Commands (Current Apps Untouched)

```sh
SCRATCH=$HOME/.cache/dowse-build
APP_DIR=$HOME/Developer/Dowse-Release/Dowse.app
cp "$SCRATCH/release/App" "$APP_DIR/Contents/MacOS/Dowse" && \
cp "$SCRATCH/release/dowse-server" "$APP_DIR/Contents/MacOS/dowse-server" && \
cp "$SCRATCH/release/dowse-mcp" "$APP_DIR/Contents/MacOS/dowse-mcp" && \
codesign --force --sign - "$APP_DIR/Contents/MacOS/dowse-server" && \
codesign --force --sign - "$APP_DIR/Contents/MacOS/dowse-mcp" && \
codesign --force --sign - "$APP_DIR"

adb install -r Companion/Android/app/build/outputs/apk/debug/app-debug.apk
xcrun simctl install booted "$HOME/.cache/dowse-ios-sim/Build/Products/Debug-iphonesimulator/DowseMobile.app"
```

## 5. Decisions Needed From You

- Would you like the next pass to focus on (a) Share to Dowse extension targets on iOS & Android, or (b) full Simulator/Emulator screenshot walkthroughs for Phases 5 & 6?
