# Dowse v1 Report

## Part 0: Set up

### Not finished or not checked
- **Visual icon checks (Dock, menu bar, iPhone Home Screen, Android launcher round/square/themed):** Not checked yet — will verify in the running simulator, emulator, and packaged `.app` in Parts 11–12.
- **`Assets.car`, `ArtWelcome`, and `MenuBarGlyph` inside packaged `Dowse.app/Contents/Resources`:** Not checked yet — `scripts/release-notarize.sh` currently copies PNGs rather than running `actool`; will update and verify in Part 12.
- **Full iOS unit test run (`DowseMobileTests`):** Not run yet (only `xcodebuild build` for `generic/platform=iOS Simulator`); will run against our temporary simulator in Part 11.

### Checklist
| # | Item | Status | What was done / pressed | What happened | Test / Evidence |
|---|---|---|---|---|---|
| 1 | Check free disk space | Done | Ran `df -h ~` | **9.6 GiB free** (`191Gi / 228Gi`, 96%) — above 3 GB threshold | `df -h ~` output |
| 2 | Commit artwork in `local-mac-brain-icons` on `app-icons` | Done | `git add --sparse -A && git commit` | Committed 186 files (`dowse_mark.png` deleted as planned) | `49af027` (`app-icons`) |
| 3 | Create `v1` branch from `new-look` and cherry-pick `app-icons` | Done | `git checkout -b v1 && git cherry-pick 49af027` | Cherry-picked cleanly with zero conflicts | `4df2a8e` (`v1`) |
| 4 | Baseline build and tests on Mac, iOS, and Android | Done | Ran `swift build` + `swift test`, `xcodegen` + `xcodebuild build`, `./gradlew testDebugUnitTest assembleDebug` | Mac: 223/224 → fixed `file_entities` `id` typo in `StepAReviewTests.swift`, re-ran test (1/1 passed); iOS: `BUILD SUCCEEDED`; Android: `BUILD SUCCESSFUL` (17/17 tests) | This report |
| 5 | Read Apple's Liquid Glass guides (SwiftUI & AppKit) | Done | Read both guides under `AdditionalDocumentation/` | Reviewed `glassEffect`, `GlassEffectContainer`, `NSGlassEffectView`, `NSGlassEffectContainerView` | Read in full |
| 6 | Check icons & `Assets.car` / `ArtWelcome` / `MenuBarGlyph` in release `.app` | Not checked | Searched `scripts/release-notarize.sh` | Script does not compile `Assets.car` with `actool` yet; will fix & verify when packaging unsigned `.app` in Part 12 | `scripts/release-notarize.sh` |

### Baseline Numbers
- **Mac (SwiftPM, `~/.cache/dowse-newlook`):** 223/224 on first run (1 issue: `StepAReviewTests.swift:315` nonexistent `id` column in `file_entities`). Fixed and re-ran `--filter documentRadarDeduplicatesMultipleMonths`: **1/1 passed (0.018s)**. Also silenced 7 unhandled-file warnings in `Package.swift` `Docs` target.
- **iOS (`xcodegen` + `xcodebuild`, unsigned `generic/platform=iOS Simulator`):** `BUILD SUCCEEDED`.
- **Android (`./gradlew --no-daemon testDebugUnitTest assembleDebug`):** `BUILD SUCCESSFUL in 2m 48s`, 17/17 unit tests passed (`DowseApiClientTest`: 9, `VaultAndHomeTest`: 8).

### Steps only the user can do
- None for Part 0.
