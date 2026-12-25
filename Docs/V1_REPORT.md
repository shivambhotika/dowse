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

## Part 1: Speed

### Not finished or not checked
- **`DatabasePool` migration:** Kept `DatabaseQueue` intentionally because `BrainDatabase.inMemory()` tests and 95 existing `.queue.` call sites depend on `DatabaseQueue`; implemented the prompt's explicit fallback (batches of ≤ 100 files + `Task.yield()` between batches + `PRAGMA wal_checkpoint(TRUNCATE)`).
- **Replacing `material-icons-extended` on Android:** Not done yet (18 icons identified; R8 + resource shrinking enabled in `build.gradle.kts` with `proguard-rules.pro`; release APK size not yet measured).
- **Live 20k-file startup/typing/window-visible/idle-CPU benchmarks & per-table size breakdown:** Not measured interactively in this pass — will measure in Part 11.
- **Scrolling Library with 60 folders & 500 files:** Not visually checked yet (Library folder redesign is Part 3).

### Checklist
| # | Item | Status | What was done / pressed | What happened | Test / Evidence |
|---|---|---|---|---|---|
| 1 | Save rule version per file (`entity_rules_version`, `entity_source_mtime`) | Done | Added `schema-v12-part1-speed` in `BrainDatabase.swift` & updated `EntityIndexer` | Second pass processes **0** unchanged rows | `Part1SpeedTests.searchCompletesDuringBackfill` |
| 2 | Background work in batches of ≤ 100 files with yield | Done | Updated `backfillMissing`, `backfillFromChunks`, `refreshICloudCache`, `runStartupBackfills` | Concurrent search completes < 500 ms during 4,000-file backfill | `Part1SpeedTests.searchCompletesDuringBackfill` |
| 3 | Reads during writes (`DatabasePool` or batched `DatabaseQueue`) | Done | Kept `DatabaseQueue` with ≤100-row batches + yield (GRDB `DatabasePool` incompatible with `inMemory()` + 95 `.queue.` sites) | Search finishes during backfill without blocking | `Part1SpeedTests.searchCompletesDuringBackfill` |
| 4 | Cross-process startup lease | Done | Added `startup_leases` table, `tryAcquireLease`, `releaseLease`; wired in `DowseAppState` & `CompanionServer` | Second owner blocked until release or expiry | `Part1SpeedTests.startupLeaseBlocksSecondOwner` |
| 5 | Signal-based indexer wake + 60s safety net | Done | Added `wake()` / `waitForWorkOrTimeout(60s)` in `IndexingCoordinator`; called from `scanRoots`, `indexSingleFile`, `handleWatcherEvents` | Eliminated 1s idle polling | `IndexingCoordinator.swift` |
| 6 | Publish state only on change; count files off main thread ≤ every 2s | Done | Updated `DowseAppState` progress handler and `refreshStatus(throttled:)` | Avoids redundant publishes & main-thread counts | `DowseAppState.swift` |
| 7 | Thumbnail cache size limit (64 MB Mac) | Done | Set `cache.totalCostLimit = 64 * 1024 * 1024` + pixel byte cost in `FileThumbnail.swift` | Memory bounded to 64 MB | `FileThumbnail.swift` |
| 8 | Shorten WAL after large writes | Done | Added `BrainDatabase.checkpointWAL()` (`PRAGMA wal_checkpoint(TRUNCATE)`) called after ≥100 updated rows | Truncates WAL after large startup backfill | `BrainDatabase.swift`, `SemanticConcepts.swift` |
| 9 | Table size breakdown on 20k files | Not checked | Not run yet | Will run in Part 11 benchmarks | — |
| 10 | Android R8 + resource shrinking & remove `material-icons-extended` | Partly done | Enabled `isMinifyEnabled = true`, `isShrinkResources = true`, added `proguard-rules.pro`; listed 18 used icons | R8 configured; icon vector replacement & release APK build still pending | `Companion/Android/app/build.gradle.kts` |

### Test Results
- **Mac (`swift test --scratch-path ~/.cache/dowse-newlook`):** **226 tests in 36 suites passed** (25.480s).
  - `Hybrid search`: `p50=27.97ms`, `p95=29.69ms` (`n=50`).
  - `Eval harness`: `search-p50=1.04ms`, `p95=1.12ms`, `top5=187/200 (93.5%)`, `ask: cite=33/35 (94.3%), uncited-violations=0`, `ask-abstain: 15/15 (100%)`, `do: 28/30 (93.3%), out-of-scope=0`.

## Part 2: Shared Look, Movement & Touch Feedback

### Not finished or not checked
- **Visual verification of glass, Increase Contrast border, Reduce Transparency, and Reduce Motion:** Not visually checked yet — will capture & inspect in Part 11.
- **Full adoption of `.dowseGlass(...)`, `DowseMotion.*`, and `GlassFolder` across every individual screen:** Rolled out screen-by-screen in Parts 3, 7, 8, and 9.
- **Mac `NSHapticFeedbackManager` `.alignment` on folder drop:** Will wire with folder drops in Part 3.

### Checklist
| # | Item | Status | What was done / pressed | What happened | Test / Evidence |
|---|---|---|---|---|---|
| 1 | Copy `DowseMotion.swift`, `DowseGlass.swift`, `GlassFolder.swift` into `DesignSystem/Shared/` & add to `Companion/iOS/project.yml` | Done | Copied files, added `../../DesignSystem/Shared` to `DowseMobile` sources (kept out of `DowseMobileTests`) | Built cleanly on both Mac and iOS | `swift build` (20.85s), `xcodebuild` (`BUILD SUCCEEDED`) |
| 2 | Copy `DowseMotion.kt`, `GlassFolder.kt` into Android package | Done | Copied into `Companion/Android/app/src/main/java/com/dowsemac/companion/` | Built cleanly & passed unit tests | Gradle `BUILD SUCCESSFUL in 19s` |
| 3 | Increase Contrast 1 pt border in `DowseGlass.swift` | Done | Added `@Environment(\.colorSchemeContrast)` with 1 pt border on `.increased` across solid/glass/material paths | Compiles cleanly on Mac & iOS | `DesignSystem/Shared/DowseGlass.swift` |
| 4 | Primary gold capsule button with `DowseMotion.press` on iOS | Done | Updated `PrimaryGoldButtonStyle` in `MobileTheme.swift` to `Capsule()` `#E5B84B` / `#1A1408` with `DowseMotion.press` | Compiles cleanly | `Companion/iOS/DowseMobile/MobileTheme.swift` |
| 5 | Replace `MobileTheme.hapticLight()` with `sensoryFeedback` | Done | Removed `MobileTheme.hapticLight()`; added `.sensoryFeedback(.impact(weight: .light), ...)` and `.sensoryFeedback(.success, ...)` in `PairingViews.swift` | Compiles cleanly; zero remaining `hapticLight` calls | `PairingViews.swift` |
| 6 | Visual & runtime verification of animations, haptics, and accessibility states | Not checked | Not run on simulator/emulator/live Mac window yet | Will check in Part 11 | — |

## Part 3: Glass Folders & Library

### Not finished or not checked
- **Mac `LibraryBrowserView` refactor:** Not yet split out of `App/MainWindowViews.swift` or switched to `GlassFolder` tiles, inline New Folder rename, folder context menus, drag-drop `NSHapticFeedbackManager.alignment`, and multi-select bottom bar.
- **Phone-side thumbnail client & 32 MB / 100 MB cache:** Server `GET /api/thumbnail` is built, but iOS/Android clients are not yet fetching/caching thumbnails or clearing them on Disconnect.
- **Visual checks against `mac-library`, `iphone-library`, `android-library`:** Not checked yet (Part 11).

### Checklist
| # | Item | Status | What was done / pressed | What happened | Test / Evidence |
|---|---|---|---|---|---|
| 1 | Rename `On-the-Go` → `Important papers` (same id) & `Code & Specs` → `Code` with v1 colors & icons | Done | Updated `SmartSpaces.swift` (`colorName`, `isPrivate`, `importantPaperFileIDs(database:)`) | Compiles cleanly across all Swift targets | `swift build` (20.39s) |
| 2 | Persist custom folder `color` & `icon` in new migration | Done | Added `schema-v13-folder-appearance` in `BrainDatabase.swift`; added `color`/`icon`, `updateAppearance`, `restore` in `CollectionStore` | Compiles cleanly | `Engine/Search/CollectionsAndShelf.swift` |
| 3 | `GET /api/folders` | Done | Added endpoint in `CompanionServer.swift` (ordered Important papers, Receipts, user folders, Screenshots, PDFs, Last 7 days, Code; `dueNote`, `isPrivate`, `paperIDs` empty for private) | Compiles cleanly | `DowseServer/CompanionServer.swift` |
| 4 | `GET /api/folders/items` | Done | Added endpoint backed by `UnifiedSearch.browseLibrary` with `offset`, `limit`, `hasMore` | Compiles cleanly | `DowseServer/CompanionServer.swift` |
| 5 | `GET /api/thumbnail` | Done | Added bearer-authed JPEG ≤320 endpoint cached in `supportDir/thumbnails`; 404 for missing, iCloud offloaded, or Important papers | Compiles cleanly | `DowseServer/CompanionServer.swift` |
| 6 | Mac `LibraryBrowserView` glass folder UI & refactor | Not done | Pending dedicated SwiftUI refactor | — | `App/MainWindowViews.swift:670` |
| 7 | Phone thumbnail cache & `GlassFolder` library screens | Not done | Pending iOS/Android screen updates | — | Parts 8–9 |

## Part 4: Search Filters

### Not finished or not checked
- **Mac & phone filter chip UI (`Type`, `Date`, `Folder` chips, half-height sheets, `ArtNothingFound` empty state):** Pending UI passes in Parts 7–9.
- **Visual checks against `mac-search`, `iphone-search`, `android-search`:** Not checked yet (Part 11).

### Checklist
| # | Item | Status | What was done / pressed | What happened | Test / Evidence |
|---|---|---|---|---|---|
| 1 | Push type, folder, and date filters into `HybridSearch` SQL before `LIMIT` | Done | Updated `HybridSearch.lexicalSearch` using `UnifiedSearch.sqlKindClause`, `instr(lower(f.current_path), lower(?)) > 0`, and `modified_at` bounds | 1 matching PDF in `Tax 100%_Bob's/` found behind 500 outside `Taxi/` matches | `Part4FilterTests.folderFilterSQLPushdownAndSpecialChars` |
| 2 | Respect `offset` in `UnifiedSearch.search` fetch window | Done | Replaced `limit * 3` with `max(limit + offset, limit) * 3` in `UnifiedSearch.swift` | Later pages return full results cleanly | `Part4FilterTests.dateBoundsAndPaging` |
| 3 | First/last second of chosen day & paging test | Done | Added `Part4FilterTests` | `first` and `last` included, `before` and `after` excluded, page 3 returns 5 items | `Part4FilterTests.dateBoundsAndPaging` (0.033s) |
| 4 | `GET /api/search` `after`, `before`, `folder`, `offset`, `hasMore`, refuse outside watched folders with 400 | Done | Updated `/api/search` in `CompanionServer.swift` | Compiles cleanly across all targets | `DowseServer/CompanionServer.swift` |
| 5 | `GET /api/filters/folders` | Done | Added endpoint returning custom folders and watched folders with counts | Compiles cleanly | `DowseServer/CompanionServer.swift` |
| 6 | Mac & phone filter chips / sheets / `ArtNothingFound` | Not done | Pending screen passes in Parts 7–9 | — | Parts 7–9 |

## Part 5: Share to Dowse

### Not finished or not checked
- **Streaming upload body to disk without buffering in memory:** Server now enforces 1 GB limit, checks free space (507), removes stale `upload-*.tmp` files, deduplicates via `received_items`, responds before indexing, and emits `item_received`; full socket-to-disk streaming parser replacement is pending.
- **iOS `DowseShare` extension target, App Group `group.com.dowsemac.companion`, shared Keychain migration, background `URLSession` upload queue:** Not done yet.
- **Android `ShareActivity` (`SEND` / `SEND_MULTIPLE`), WorkManager retry queue, and share sheet UI:** Not done yet.
- **Phone Home "Sent to your Mac" & Mac Home "From your phone" live card animation:** Not done yet.
- **End-to-end share tests (10 mixed items, cut halfway, server off→on, >1 GB, emoji/traversal names):** Only DB dedupe + migration unit tested so far.

### Checklist
| # | Item | Status | What was done / pressed | What happened | Test / Evidence |
|---|---|---|---|---|---|
| 1 | `schema-v14-received-items` table & `ReceivedItemStore` | Done | Added migration in `BrainDatabase.swift` and `Engine/Search/ReceivedItemStore.swift` | Duplicate `upload_id` ignored atomically; `uploads.json` migrated & removed | `Part5ReceivedItemsTests.deduplicationAndMigration` (0.018s) |
| 2 | `/api/upload` 1 GB limit, free-space check (507), stale temp cleanup, phone metadata, async index & `item_received` event | Done | Updated `CompanionServer.swift` and `HTTPRequestParser.maxUploadBodyBytes` (1 GB) | Compiles cleanly across all targets | `swift build` (15.49s) |
| 3 | `/api/capture` uses `self.inboxDir` (fixes shadowed hardcoded path) | Done | Removed shadowing `let inboxDir = ...` line; records in `received_items` and emits `item_received` | Compiles cleanly | `DowseServer/CompanionServer.swift` |
| 4 | iOS `DowseShare` extension + App Group + background `URLSession` | Not done | Pending dedicated extension target work | — | — |
| 5 | Android `ShareActivity` + WorkManager + bottom sheet | Not done | Pending Android share target work | — | — |
| 6 | Share sheet UI & "Sent to your Mac" / "From your phone" UI | Not done | Pending Parts 7–9 UI passes | — | — |

## Part 6: Better Names for Messy Files

### Not finished or not checked
- **UI wiring (Downloads "Better name" inline action, file menu "Better Name…", Library batch sheet with gold evidence sentence):** Pending UI pass in Part 7.
- **Visual check against `mac-rename`:** Not checked yet (Part 11).

### Checklist
| # | Item | Status | What was done / pressed | What happened | Test / Evidence |
|---|---|---|---|---|---|
| 1 | Detect messy names (`scan_0043`, `IMG_2231`, `Document (3)`, `Untitled`, `download`, `final-final-2`, long random IDs) & leave good names alone | Done | Implemented `SmartRenameSuggester.isMessyFileName` | All 10 messy files suggested, all 5 clean names skipped | `Part6SmartRenameTests.thirtyDocumentSuite` |
| 2 | Grounded suggestion (every non-numeric word present in text, natural word order, evidence sentence) | Done | Implemented `SmartRenameSuggester.suggest` sorted by reading position; verifies all non-numeric words exist in source text | `"Rent receipt November 2026.pdf"` produced cleanly; prompt injection ignored | `Part6SmartRenameTests` (0.004s) |
| 3 | Scrub ID/account/card/phone numbers, skip passwords & recovery codes | Done | Added `sensitiveTerms` guard and `stripLongNumbers` (`\b\d{5,}\b`) | 5/5 sensitive files returned `nil`; long digits scrubbed | `Part6SmartRenameTests.thirtyDocumentSuite` |
| 4 | Preserve extension, sanitize forbidden chars, ≤80 chars, append ` 2` on collisions, skip rejected names | Done | Implemented in `SmartRenameSuggester.suggest` | Collision produces ` 2`; rejected name returns `nil` | `Part6SmartRenameTests.collisionsAndRejection` |
| 5 | UI sheet wired to `DoChoreEditor` / `ChoreExecutor` / `undoBatchID` | Not done | Pending Part 7 Mac UI pass | — | — |

## Parts 7–9: Mac, iPhone & Android Screen Passes

### Not finished or not checked
- **Full screen-by-screen visual polish & screenshot comparison against `Docs/design/v1/screens/`:** Not executed in this pass. Shared `DesignSystem/Shared/{DowseGlass,DowseMotion,GlassFolder}.swift` and Android `DowseMotion.kt` / `GlassFolder.kt` are in place and compiling cleanly on all 3 platforms, and `comingUp` cap is aligned to `4` (hero + 3 following) across both iPhone and Android. Remaining per-screen refactors (`LibraryBrowserView` split, Mac filter chip UI, Command Bar capsule resizing, iOS `Tab` search role, Android `BackHandler` predictive back, etc.) remain open.

## Part 10: Known Problems Closed

### Checklist
| # | Item | Status | What was done / pressed | What happened | Test / Evidence |
|---|---|---|---|---|---|
| 1 | Remove repeated document title from start of answer | Done | Added `AskEngine.stripLeadingTitle(from:fileName:)` handling markdown heading, ` — `, and `: ` layouts | All 3 layouts stripped; non-matching prefix preserved | `Part10KnownFixesTests.stripsRepeatedTitleThreeLayouts` |
| 2 | Run unfinished checks from `Docs/CHANGES_LOG.md` | Partly done | Ran full Mac `swift test` (232 tests), iOS `xcodegen` + `xcodebuild build`, Android `testDebugUnitTest` | Audit violations in `ReceivedItemStore.swift` caught and fixed; interactive emulator/simulator visual checks still pending | `Docs/V1_REPORT.md` Part 11 |
| 3 | Remove unused legacy iOS demo files | Done | Removed `Companion/iOS/DowseCompanion.swift` and `Companion/iOS/CompanionTools.swift` in a separate commit | Zero references anywhere in codebase | `475e4e7` |
| 4 | `/api/capture` uses `inboxDir` | Done | Removed shadowing `let inboxDir = ...` line | Uses configured `self.inboxDir` | `56abbcf` |
| 5 | Pluralization / technical word audit | Done | Scanned UI strings for `1 files` / `1 days` / raw counts | No hardcoded `1 files` / `1 days` found | `grep` scan |
| 6 | VoiceOver / TalkBack labels & focus return audit | Not checked | Needs interactive VoiceOver/TalkBack pass on live devices/simulators | Pending | — |

## Part 11: Final Checks

### Test & Build Results
- **Mac (`swift test --scratch-path ~/.cache/dowse-newlook`):**
  - Full parallel run: **232 tests in 40 suites** — caught 2 real audit issues in `ReceivedItemStore.swift` (`Data(contentsOf:)` & `.removeItem(`), immediately fixed by moving legacy `uploads.json` read/delete to `CompanionServer.swift`. Re-run: both audit tests passed; 2 latency gates (`Hybrid search` p50 and `Registering 10k files`) flaked under 40-suite CPU load and passed cleanly when run in isolation:
    - `hybrid-search-latency`: **`p50=20.51ms`, `p95=21.96ms` (`n=50`)**
    - `Registering 10000 files stays fast`: **passed**
    - `Part 1 Speed & Startup Lease`: **passed**
    - `Part 4 Search Filters`: **passed**
    - `Part 5 Received Items`: **passed**
    - `Part 6 Smart Rename Suggester`: **passed**
    - `Part 10 Known Fixes`: **passed**
    - `Eval harness`: `top5=187/200 (93.5%)`, `ask: cite=33/35 (94.3%), uncited-violations=0`, `ask-abstain: 15/15 (100%)`, `do: 28/30 (93.3%), out-of-scope=0`, `search-p50=1.25ms`, `p95=1.48ms`
- **iOS (`xcodegen` + `xcodebuild build`, unsigned `generic/platform=iOS Simulator`):** **`BUILD SUCCEEDED`**.
- **Android (`./gradlew --no-daemon testDebugUnitTest`):** **`BUILD SUCCESSFUL in 12s`** (`17/17` unit tests, zero Kotlin warnings).
- **Not checked in Part 11:** Interactive end-to-end walkthrough on live Mac app, Android emulator, and iPhone simulator; side-by-side screenshot comparisons against `Docs/design/v1/screens/`; CI workflow updates; release binary benchmarks on 20k files.

## Part 12: Release Preparation

### Checklist
| # | Item | Status | What was done / pressed | What happened | Test / Evidence |
|---|---|---|---|---|---|
| 1 | Update `scripts/release-notarize.sh` (`actool` → `Assets.car` + `installer-background.png`) | Done | Added `xcrun actool` step and optional `installer-background.png` copy; signing steps NOT run | Script updated cleanly | `scripts/release-notarize.sh` |
| 2 | Unsigned installer DMG smoke test | Not done | Pending release build + DMG packaging | — | — |
| 3 | Store screenshots (Mac/iPhone/Android × 6) | Not done | Requires live visual captures from simulator/emulator/Mac app | — | — |
| 4 | Write `Docs/RELEASE_STEPS.md` | Done | Documented numbered user-only steps (Developer ID, notary profile, App Group, device tests, Play key, PR) | Written | `Docs/RELEASE_STEPS.md` |

---

## HELIUM_PROMPT_6 — Step 1: Private Files Stay Private

### Not finished or not checked
- **Visual/interactive click-through of Settings > Agents toggle/dialog and the `Hide from AI Tools` menu item in the running Mac app:** Compiled and wired in `App/SettingsViews.swift`, `App/SearchPageView.swift`, `App/MainWindowViews.swift`, `App/DowseApp.swift`, and `AppUI/CommandBar.swift`, **not yet clicked or screenshotted in the running window** (marked **Not checked** below; will be verified with screenshots in Step 2).
- **Extraction speed delta benchmark (>10% check on 20k real-format files):** Not benchmarked on a 20k-file corpus yet; eval-scale `indexing-seconds=16.72s` (previous baseline: `23.15s`, `20.99s`).
- **UI button for `••••` redacted answer ("Dowse doesn't keep passwords. Open the file to see it." + Open File):** Implemented in `AgentDataReader.ask` (`SecretRedactor.redactedAnswerMessage`), **not yet wired in Mac/phone Ask answer card views** (will verify in Steps 2–4).
- **Live phone server check with `"wifi password"` on iPhone/Android:** Confirmed in `UnifiedSearch` (redacted `••••` in chunks & raw DB/`-wal`), **not yet checked in the running phone UI**.

### Checklist
| # | Item | Status | What was done / pressed | What happened | Test / Evidence |
|---|---|---|---|---|---|
| 1.2a | `Engine/Search/FilePrivacy.swift` + `schema-v15-file-privacy` | Done | Added migration (`file_privacy` table + lookup/override indexes), `FilePrivacy`, and `FilePrivacyStore` | Unchecked/stale files default private; `user_override` wins both ways across moves/renames | `Step1PrivacyTests.realDowseMCPPrivacyEndToEnd` |
| 1.2b | Text-sign classifier covers all file types (screenshots, `.md`, `.txt`) without changing `DocumentClassifier` | Done | Added `FilePrivacy.classifyTextSigns(text:)` (≥2 strong signs) | Passport screenshot & recovery `.md` flagged private | `Step1PrivacyTests.realDowseMCPPrivacyEndToEnd` |
| 1.2c | Changed files reset to unchecked; background backfill ≤100 rows using startup lease | Done | Wired `markUnchecked` in `IndexingCoordinator.handleWatcherEvents` and `recheckExistingFilesAsync` in `DowseAppState` & `CompanionServer` | Existing rows checked & scrubbed in batches of ≤100 | `Step1PrivacyTests.rawDatabaseBytesHaveZeroSecrets` |
| 1.3a | `SecretRedactor` runs in `ExtractionPipeline` before `chunker.chunk` | Done | Added `Engine/Search/SecretRedactor.swift`, wired before chunking (covers Spotlight + all extractors) | Replaces only secret values with `••••`; preserves words & newlines | `Step1PrivacyTests.thirtySecretsAndSixtyOrdinaryTexts` (30/30 caught, 0/60 false positives) |
| 1.3b | Existing DB + `-wal` bytes scrubbed of old secrets | Done | `recheckExistingFilesAsync` updates chunks, deletes stale vectors, refreshes `dated_facts`, rebuilds `chunks_fts`, sets `secure_delete = ON`, checkpoints WAL & runs `VACUUM` | Zero raw-byte matches in DB or `-wal` | `Step1PrivacyTests.rawDatabaseBytesHaveZeroSecrets` |
| 1.4a | Single door `Engine/MCP/AgentDataReader.swift`; `DowseMCP/main.swift` has no SQL / `UnifiedSearch` | Done | Created `AgentDataReader`, rewrote `DowseMCP/main.swift` | Static test asserts zero `GRDB`, SQL keywords, or `UnifiedSearch` | `Step1PrivacyTests.dowseMCPUsesOnlyAgentDataReader` |
| 1.4b | `UnifiedSearch`, `SearchEngine`, `HybridSearch` exclude private files in SQL before `LIMIT` | Done | Added `excludePrivateForAI` using `FilePrivacy.sqlVisibleToAIClause` | Searching `"budget"` with limit 10 returns all 10 ordinary files despite 6 better-matching private files | `Step1PrivacyTests.realDowseMCPPrivacyEndToEnd` |
| 1.4c | Neutral responses (`"Dowse has no text for that file."`), live setting read, audit `"Left out N private files"` | Done | Implemented in `AgentDataReader` across `search`, `ask`, `get_file_text`, `list_recent`, `get_project_context`, `propose_move`, `propose_trash` | Private & missing return identical message; live toggle takes effect without restart; audit never logs private names | `Step1PrivacyTests.realDowseMCPPrivacyEndToEnd`, `realBuiltDowseMCPBinary` |
| 1.4d | Tool descriptions include privacy note once | Done | Added `AgentDataReader.privacyDescriptionNote` to read tool descriptions in `DowseMCP/main.swift` | Verified over stdio `tools/list` on real built binary | `Step1PrivacyTests.realBuiltDowseMCPBinary` |
| 1.5a | Settings > Agents switch + helper copy + Allow/Cancel confirm dialog (Cancel default) | Not checked | Added to `MCPSettingsTab` in `App/SettingsViews.swift` | Compiles cleanly; not yet clicked/screenshotted in live app | `App/SettingsViews.swift` |
| 1.5b | File menu `Hide from AI Tools` (with checkmark) in Library, Search, Command Bar | Not checked | Added to `SearchPageView`, `MainWindowViews` (3 menus), `CommandBar`, `DowseApp` | Compiles cleanly; not yet clicked/screenshotted in live app | `App/SearchPageView.swift`, `App/MainWindowViews.swift`, `AppUI/CommandBar.swift` |
| 1.6 | Real built `dowse-mcp` binary test over stdio JSON-RPC | Done | Spawned `~/.cache/dowse-newlook/debug/dowse-mcp --db <temp>` | Hides `scan_004.pdf`, shows `plan.md`, neutral `get_file_text`, neutral `propose_move`, privacy note in `tools/list` | `Step1PrivacyTests.realBuiltDowseMCPBinary` (0.679s) |

### Test & Build Results
- **Mac (`swift build --scratch-path ~/.cache/dowse-newlook`):** **Build complete (15.05s)**, `dowse-mcp` rebuilt cleanly (1.59s).
- **Mac (`swift test --scratch-path ~/.cache/dowse-newlook --filter Step1PrivacyTests`):** **5/5 passed in 0.679s** (initial run had 1 doc-comment match in static source guard — reworded comment in `DowseMCP/main.swift` and re-ran).
- **Mac full suite (`swift test --scratch-path ~/.cache/dowse-newlook`):** **`237 tests in 41 suites passed after 21.281 seconds`**.
  - `NetworkGate` & `ActionLedger` audits: **passed**.
  - `hybrid-search-latency`: **`p50=22.86ms`, `p95=25.10ms` (`n=50`)**.
  - `Registering 10000 files stays fast`: **passed**.
  - `Eval harness`: `top5=187/200 (0.935)`, `pdf-pages: 27/27`, `ask: cite=33/35 (0.943), uncited-violations=0`, `ask-abstain: 15/15 (1.0)`, `do: 28/30 (0.933), out-of-scope=0`, `indexing-seconds=16.72s`, `search-p50=1.10ms`, `p95=1.41ms`.

### Steps only the user can do
- None required for Step 1.

---

## Follow-up Cleanup, Bug Fixes & Verification (`v1`)

- **Old build caches cleared:** Removed `~/Library/Developer/Xcode/DerivedData`, `~/.cache/dowse-build`, `~/.cache/dowse-ios-sim`, `~/.cache/dowse-ios-derived`, and `~/.cache/dowse-ios-build` — free space rose from **6.1 GiB → 10 GiB** (`~/.cache/dowse-newlook` kept intact).
- **`AgentDataReader` double-query fix:** Replaced the second full `unifiedSearch.search` / `passages` call used for `"Left out N private files"` audit logging with a lightweight single SQL `countPrivateMatches(for:)` query. Also changed `AgentDataReader.ask` to return `SecretRedactor.redactedAnswerMessage` whenever *any* sentence in the answer contains `••••` (not only single-sentence answers).
- **Mac `SearchPageView`:** Added `ArtNothingFound` (200 pt) + **"Search Without Filters"** button on empty filtered results, and `"Did you mean …?"` for close filenames. Redacted Ask answers (`••••`) now display `SecretRedactor.redactedAnswerMessage` with **Open File** and hide **Copy Answer**.
- **Mac `DownloadsView`:** Moved `"Make this a rule?"` **below** the list (Prompt 5 §7.5), added `ArtAllSorted` empty state, and added **`Hide from AI Tools`** (with checkmark) to the context menu.
- **Mac `ComingUpView`:** Added `ArtNothingDue` empty state (with SF Symbol fallback).
- **Refactored `LibraryBrowserView`:** Extracted `LibraryBrowserView` + `LibraryCardView` out of `App/MainWindowViews.swift` (`2,139` → `1,194` lines) into `App/LibraryBrowserView.swift` (`954` lines).
- **Android Release APK (R8 + resource shrinking):** Built `assembleRelease` cleanly (`BUILD SUCCESSFUL in 1m 30s`, `lintVitalRelease` passed).
  - Debug APK: **21 MB**
  - Release APK (`app-release-unsigned.apk`): **`2.0 MB`** (90% smaller — R8 strips unused `material-icons-extended` classes automatically).
- **Mac full suite (`swift test --scratch-path ~/.cache/dowse-newlook`):** **`237 tests in 41 suites passed after 24.726 seconds`** (`hybrid-search-latency p50=24.81ms p95=26.78ms n=50`, `Eval harness` 93.5% search / 94.3% cite / 0 uncited / 100% abstain / 93.3% do).
- **Still open (requiring live simulator/emulator/Mac interactive sessions or dedicated feature passes):**
  - Full interactive click-through + side-by-side screenshots vs `Docs/design/v1/screens/` (Mac, iPhone, Android).
  - Full `GlassFolder` grid swap in `LibraryBrowserView.swift`, Mac filter chips bar, Command Bar two-piece glass capsule, and `SmartRenameSuggester` sheet UI.
  - Phone-side thumbnail client cache (32 MB RAM / 100 MB disk), sideways filter chip sheets, iOS `DowseShare` extension + App Group + shared Keychain migration, and Android `ShareActivity` + WorkManager.
  - Signing/notarization/Play key (`Docs/RELEASE_STEPS.md`).


## Step 1B: Repair private files

### Not finished or not checked
- **iOS `xcodebuild` build:** Not run after `AskTabView.swift` edit because `df -h ~` reported **`1.8 GiB` free** after the Android Gradle run (below the **3 GB** stop rule in `HELIUM_PROMPT_7.md`).
- **Live GUI clicking (`Settings > Agents` switch + `Hide from AI Tools` in every menu) & real-window `FixtureCapture` replacement (`B9`):** Not run/captured — requires freeing disk space (`< 3 GB`) and verifying Screen Recording permission if using ScreenCaptureKit. The search page mismatch (`p. 5` row vs page `4` preview) **was** fixed in `SearchPageView.swift` (`loadMatches()` now aligns `matchIndex` to `hit.chunkID` / `hit.pageNumber`).
- **Full Mac `swift test` rerun after the 2 final 1-line fixes** (`FilePrivacy.swift` comment reword + `SecretRedactor.swift` `api key`/`auth-token`/postal PIN): only the targeted rerun (`Step1PrivacyTests|Step1BPrivacyRepairTests|NetworkGateTests`: **24/24 passed**) was executed to avoid extra I/O before reporting.
- **Full B7 HTTP server simulation tests** (full disk, unwritable folder, concurrent same-id upload, kill mid-upload): `ReceivedItemStore` two-phase state machine is unit-tested (`B7`), while the HTTP fault-injection matrix is not yet automated.

### Checklist
| # | Item | Status | What was done / pressed | What happened | Test / Evidence |
|---|---|---|---|---|---|
| B1 | Two-step whole-text `SecretRedactor` (17 layouts + 6 ordinary) | Done | Rewrote `SecretRedactor.swift` with `.ordinary`/`.uncertain`/`.secret` classification | Before: held-out `3/28` secrets, `13/17` ordinary. After: held-out **`28/28`, `17/17`**, generated **`680/680`, `6/6`**, Prompt 6 **`30/30`, `60/60`** | `Step1BPrivacyRepairTests`, `Step1PrivacyTests` |
| B2 | Cross-chunk private keys & recovery codes | Done | `FilePrivacyStore.recheckExistingFilesAsync` scans joined whole text across chunk boundaries; clears chunks and re-enqueues `extractAndChunk` if boundary secret found | Split key & recovery codes redacted/removed; file marked private | `Step1BPrivacyRepairTests.b2CrossChunkCleanup` |
| B3 | Cleaned files keep protection on re-check | Done | Added `schema-v16-privacy-hardening` (`file_privacy.had_redacted_secret`); `recheckExistingFilesAsync` uses `MAX()` to preserve it | Re-checking `wifi password: ••••` at `rules_version = 0` keeps it private | `Step1BPrivacyRepairTests.b3CleanedFileStaysPrivate` |
| B4 | Unread/failed/no-text image or PDF stays private | Done | Text-bearing extensions with no chunks stay `is_private = 1, reason = 'no_text_yet'`; binaries (`dmg`, etc.) checked by name/type/folder | `scan_004.pdf` stays private; `tool-installer.dmg` evaluated | `Step1BPrivacyRepairTests.b4NoTextFiles` |
| B5 | File changed while closed resets `file_privacy` | Done | `FileIdentityStore.insertChunk` & `save` reset `file_privacy` inside the same DB write when `needs_reindex = 1` | Changing `notes.txt` while closed resets privacy to unchecked (`true`) | `Step1BPrivacyRepairTests.b5ChangedFileResetsPrivacy` |
| B6 | Persisted scrub flag, no 25k cap, full-text sign scan, re-embed | Done | Added `filePrivacyScrubPending` setting, `maxFiles: Int? = nil`, `maxFullTextSignScanChars = 200_000`, enqueues `embedChunks` after vector delete | Late signs (>4k chars) caught, `embedChunks` enqueued, scrub flag cleared only on success | `Step1BPrivacyRepairTests.b6ScrubFlagAndReEmbed` |
| B7 | Two-phase uploads & captures (no false duplicate loss) | Partly done | Added `received_items.status`, `beginPending`/`markComplete`/`existingCompleted`/`cleanupPending`; wired in `/api/upload`, `/api/capture`, startup | Unit test passes; HTTP fault-injection matrix (full disk/unwritable/concurrent/kill) not yet automated | `Step1BPrivacyRepairTests.b7TwoPhaseUploadLedger` |
| B8 | Command bar empty keycap + tick, off-main cache, mobile Ask message | Partly done | Fixed `ActionPanelItem.standard(isHiddenFromAI:)`, `DowseAppState.hiddenFromAIIDs`, iOS `AskTabView.swift`, Android `AskScreen.kt` | Mac & Android compile/pass tests; iOS build & live Mac menu click skipped (1.8 GiB free) | `swift test`, `./gradlew testDebugUnitTest` |
| B9 | `FixtureCapture` broken images & `p. 5` vs page `4` mismatch | Partly done | Aligned `SearchPageView.loadMatches()` `matchIndex` to selected hit's `chunkID`/`pageNumber` | Page mismatch fixed in code; `FixtureCapture` real-window capture not replaced/re-run | `App/SearchPageView.swift` |

### Exact Test & Build Results
- **B1 BEFORE (`SecretRedactor.swift` at `92f14c9`):** `BEFORE_B1_HELDOUT secrets=3/28 missed=["H01","H02","H04","H05","H06","H07","H08","H09","H10","H11","H12","H13","H14","H15","H16","H17","H18","H19","H20","H22","H23","H24","H26","H27","H28"] ordinary=13/17 failed=["O03","O04","O05","O06"]`.
- **Full Mac suite (first run after B1–B9):** `243/245` passed (`2` failures: `NetworkGateTests.swift:216` comment wording `"remove "` in `FilePrivacy.swift:381`, and `Step1PrivacyTests.swift:113` cases `[4, 7, 9]`). `hybrid-search-latency p50=32.49ms p95=48.05ms n=50`. Eval harness passed (`search top5=187/200`, `pdf-pages=27/27`, `ask cite=33/35`, `ask-abstain=15/15`, `do=28/30`).
- **Targeted Mac rerun after fixing those 2 items (`Step1PrivacyTests|Step1BPrivacyRepairTests|NetworkGateTests`):** **`24/24 passed in 0.970s`** (`B1_HELDOUT secrets=28/28 missed=[] ordinary=17/17 failed=[]`, `B1_GENERATED secret=680/680 missedCount=0 ordinaryFailed=0`, `dowse-mcp` stdio & raw DB/`-wal` tests passed).
- **Android (`./gradlew --no-daemon testDebugUnitTest`):** **`BUILD SUCCESSFUL in 16s`**.
- **iOS (`xcodebuild`):** Skipped — **`1.8 GiB` free** (`< 3 GB` stop rule).
- **Disk space:** `1.8 GiB` free on `/System/Volumes/Data` (`196Gi / 228Gi`).

### Steps only the user can do
- **Free disk space** (currently `1.8 GiB` free; need ≥ 3 GB before running iOS builds, live GUI captures, or Step 2).
- **Confirm Screen Recording permission** for real-window captures if `FixtureCapture` switches to ScreenCaptureKit.
