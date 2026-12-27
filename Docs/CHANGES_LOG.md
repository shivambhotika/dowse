# Dowse Changes & Commit Log

Living log of code changes, commits, verification results, and open items.
**Rule:** Update this file every time code is written and committed (see [AGENTS.md](../AGENTS.md)).

Folders, branches, open work and the release state are in [AGENTS.md](../AGENTS.md), sections 0 and 10.

## Version 1.1.2 , released 2026-12-28

Mac only. No database change.

- **Phone access after a restart:** the switch "Keep phone access on" was saved but never read when Dowse opened, so phones could not connect until someone turned it off and on. `applicationDidFinishLaunching` now calls `CompanionServerController.startIfKeptOn()`.
- A Debug run with `--storage-root` now gives its phone server port 18942 and folders inside that root, so it never uses the real data.
- New test target `AppTests`, which can test code in `App/`.
- Checked by opening a test copy of the app with made-up data: with the switch on, the phone server answered; with it off, it did not start; it stopped when the app closed. No real phone was used.
- Tests: all 264 passed on an Apple chip. On Intel under Rosetta 262 of 264 passed. The two failures were speed limits, the same two as before: 10,000 files in 2.26 s against 2 s, and search at 58 ms against 35 ms.
- `Dowse-1.1.2.dmg`, build 132, commit `4dcf968`, SHA-256 `e3fae48bf8b62f0b7638007288988c87262f6b0d5ae67d16e5a3cd39fcc63d8f`. Apple accepted the app and the DMG. The app holds the licence notices.
- Checked in the final file: approval on both, all three programs hold both chip types, and `dowse-server` and `dowse-mcp` start on each. The live download matches the original.
- Not checked: a real phone, a real Intel Mac, and the final app's window with the owner's data.
- Still open: connecting a phone does not turn the switch on, and the switch is off at first. So after a restart, phones connect only for people who turned it on under Advanced.

## Project tidy-up, 2026-12-27

No change to how the apps work.

- One folder and one branch: the website, the app code and the guides are joined in `main`, and the project is named `dowse`.
- Private details in an old test (a tax number and part of a file name) were replaced with made-up ones in every version. Commit ids in this file were updated to match.
- New: `CHANGELOG.md`, `PRIVACY.md`, `SECURITY.md`, `CONTRIBUTING.md`, `THIRD_PARTY_NOTICES.md`, an issue form and `website/licenses.html`. New, shorter `README.md`.
- Old plans, reports and prompts moved to `Docs/history/`.
- The Mac release script now puts the licence notices inside the app.

## Version 1.1.1 , released 2026-12-27

Mac only. Fixes what the owner saw in 1.1.0 on a library of 114,600 files: a slow app, a sidebar pushed off the window, and wrong dates. No database change.

**Speed**
- `FileIdentityStore.registerFiles` read every row of `files` for each single file. Up to 1,000 files are now looked up by index.
- SQLite chose the index on `is_deleted` for path and inode lookups, which matches every file. Those lookups now say `+is_deleted = 0`. **Keep the plus sign.** Check new lookups with `EXPLAIN QUERY PLAN`.
- `BrainDatabase.queue` is a `DatabasePool` for the real database, so screens read while background work writes. Tests in memory still use a `DatabaseQueue`.
- `scanRoots` skips files that were already read and did not change, and queues the rest 100 at a time.
- The date scan no longer counts the whole library for every 100 files. Its patterns are built once.
- Screens refresh their file count every 10 seconds while indexing, not every 2.

**Coming Up**
- Dates come only from papers, letters, sheets and pictures (`DatedFactSource`). Code, Markdown, software projects and tool folders are left out, and old dates from them are cleared.

**Look**
- `ListAndDetail` replaces `HSplitView` on Coming Up, Search and Library. `HSplitView` inside `NavigationSplitView` pushed the sidebar left. The line between the two sides can no longer be dragged.
- Library shows two or three columns, wide pictures stay inside their cards, and DMG and MP4 files show their own type.
- Do not put a wrapping `Layout` in the main window: its smallest size is very tall, and it broke the window in a test.

**Installer**
- The release script uses the saved window layout `Docs/brand/installer-layout.dsstore`. Finder mixed up two disks named Dowse when an older installer was open.

**Release**
- `Dowse-1.1.1.dmg`, build 124, SHA-256 `853d868769de797344494f57c8557d55dd6acc1bb24e49081ede1a242113d817`. Apple accepted the app and the DMG.
- Checked in the final file: approval on both, all three programs hold both chip types, and `dowse-server` and `dowse-mcp` start on each. The live download matches the original.
- Tests: see [AGENTS.md](../AGENTS.md), section 7. Not checked: real Intel Mac, the owner's real library.

## Version 1.1.0 , released 2026-12-26

Mac only. Adds Intel Macs. The phone apps stay at 1.0.0. No database change.

### `8013f22` — the commit that 1.1.0 was built from
- `dowse-mcp` and `project.yml` now say 1.1.0. The iPhone and Android versions went back to 1.0.0.
- `B7UploadFaultTests` uses the server built beside the test bundle. Before this, an Intel run tested the Apple chip server.
- Checked: 259 of 259 tests on an Apple chip. On Intel under Rosetta, the server, upgrade and wording suites (10 of 10), confirmed to start the Intel server.

### `237080c`
- The AI page in Settings names the right chip. `QueryRewriter` and `RuleCompiler` use the shared `AppleFoundationModelsSupport.isAvailable`.
- New `B7UploadFaultTests`: tests the real server with failed, repeated and simultaneous uploads.
- Checked: 259 of 259 on an Apple chip. 257 of 259 on Intel under Rosetta; the two failures were speed limits.

### `bcf804d`
- `scripts/release-notarize.sh` builds for both chips and joins them. The file is now `Dowse-<version>.dmg`, about 20 MB.
- `isRealIntelMac()` and plain wording for Intel Macs, with `IntelSupportTests`.
- New `Docs/INTEL_TEST.md`.

### Release
- `Dowse-1.1.0.dmg`, build 121, SHA-256 `d2f448b3f2a132cba3d13f318db34bba9cb3be9f414fdc63817df9869a356f13`. Apple accepted the app and the DMG.
- Checked in the final file: approval on both, all three programs hold both chip types, and `dowse-server` and `dowse-mcp` start on each. The live download matches the original.

### Not checked
A real Intel Mac, and the main window of the release build.

## Commit History on `v1` (Most Recent First)

### Current commit (`v1`) — Safe upgrade backup/errors & browser-only Check for Updates
- **Job 1 (Safe upgrade):** Updated `Engine/Index/BrainDatabase.swift` to detect pending migrations on existing databases, write an online WAL-safe backup (`<path>.pre-upgrade-backup`) via GRDB `backup(to:)`, and throw plain-words `BrainDatabaseError.upgradeFailed` leaving original data untouched if migration fails. Updated `App/DowseApp.swift` to display startup errors plainly instead of an endless `ProgressView()`. Added `Tests/EngineTests/SafeUpgradeTests.swift` covering full upgrade from `schema-v11`, interrupted upgrade resuming from `schema-v13`, and failed upgrade safety.
- **Job 2 (Check for updates):** Added single-source-of-truth `Engine/Network/UpdateConfig.swift` (`DowseUpdateConfig.downloadPageURLString`, default `""`). Added browser-only `Check for Updates…` (via `NSWorkspace.shared.open`) in the Dowse menu (`App/DowseApp.swift`) and Settings → Storage (`App/SettingsViews.swift`), hidden while the URL is empty or invalid.
- **Job 3 (Website pictures):** Not captured — disk space is **`1.6 GiB` free** (`< 3 GB` stop rule) and `FixtureCapture` still uses `cacheDisplay` (which renders broken white/black regions on macOS 26). Left `Docs/website-shots/` unpopulated rather than copying mockups.
- **Verified:** `SafeUpgradeTests` (`4/4` passed in `0.227s`), `NetworkGateTests` (both static audits passed), zero new warnings.

### `0ae16f2` — 2026-12-25 (`v1`) — Step 1B: Repair private files, two-step SecretRedactor, schema-v16, two-phase uploads
- Added `schema-v16-privacy-hardening` (`file_privacy.had_redacted_secret`, `received_items.status` + index) in `Engine/Index/BrainDatabase.swift`.
- Rewrote `Engine/Search/SecretRedactor.swift` as a two-step whole-text detector returning `.ordinary` / `.uncertain` / `.secret` (covers all 17 prompt layouts, compound names, markdown bold/tables, CSV columns, URL `user:pass`, code secret assignments, Diceware passphrases, next-line values, prose `is`/`was`, and Indian postal PIN vs secret PIN).
  - **Before:** held-out `3/28` secrets, `13/17` ordinary.
  - **After:** held-out **`28/28` secrets, `17/17` ordinary**; generated **`680/680` secrets, `6/6` ordinary**; Prompt 6 **`30/30` secrets, `60/60` ordinary**.
- Hardened `Engine/Search/FilePrivacy.swift`, `Engine/Extract/ExtractionPipeline.swift`, and `Engine/Files/FileIdentityStore.swift`: cross-chunk secret scan + re-extraction fallback (B2), persistent `had_redacted_secret` (B3), unread/no-text docs/images/PDFs kept private (B4), `file_privacy` reset in same DB write as `needs_reindex` (B5), persisted `filePrivacyScrubPending` flag, no 25k cap, 200k full-text sign scan limit, re-enqueue `embedChunks` after vector deletion (B6).
- Hardened `Engine/Search/ReceivedItemStore.swift` & `DowseServer/CompanionServer.swift`: two-phase `pending` → move → `complete` for both `/api/upload` and `/api/capture`, startup `cleanupPending()`, only `complete` returns `"duplicate": true` (B7).
- Removed empty shortcut keycap & added live checkmark on Command Bar `Hide from AI Tools`; cached `hiddenFromAIIDs` off main thread in `DowseAppState`; added redacted `••••` Open File message on iOS `AskTabView.swift` & Android `AskScreen.kt` (B8).
- Aligned `SearchPageView.loadMatches()` `matchIndex` with the selected hit's `chunkID`/`pageNumber` so row badge and preview page always agree (B9).
- Added `Tests/EngineTests/Step1BPrivacyRepairTests.swift` (8/8 passed).
- **Verified:**
  - Full Mac suite (prior to 2 tiny regex/comment fixes): `243/245` (`Step1BPrivacyRepairTests` 8/8, `dowse-mcp` & raw-byte tests passed, `hybrid-search-latency p50=32.49ms p95=48.05ms`, eval harness passed).
  - Targeted rerun after fixes (`Step1PrivacyTests|Step1BPrivacyRepairTests|NetworkGateTests`): **`24/24` passed in 0.970s**.
  - Android `testDebugUnitTest`: **`BUILD SUCCESSFUL in 16s`**.
  - iOS build & live GUI window/capture verification skipped due to low disk (`1.8 GiB` free, `< 3 GB` stop rule).

### `932d763` — 2026-12-25 (`v1`) — Cleanup, bug sweep, Library split, R8 release APK check
- Cleared ~`3.9 GB` of stale build caches (`DerivedData`, `~/.cache/dowse-build`, `~/.cache/dowse-ios-*`) → **10 GiB free**.
- Optimized `AgentDataReader.search` and `ask` to use lightweight SQL `countPrivateMatches(for:)` instead of running duplicate hybrid/passage searches; redacted multi-sentence answers containing `••••`.
- Extracted `LibraryBrowserView` + `LibraryCardView` into `App/LibraryBrowserView.swift` (`954` lines), shrinking `App/MainWindowViews.swift` from `2,139` to `1,194` lines.
- Wired `ArtNothingFound` + `"Search Without Filters"` + redacted `••••` Open File card in `App/SearchPageView.swift`; moved `"Make this a rule?"` below list + added `ArtAllSorted` & `Hide from AI Tools` in `App/DownloadsView.swift`; added `ArtNothingDue` in `App/ComingUpView.swift`.
- Verified Android `assembleRelease` with R8 + resource shrinking: **`2.0 MB`** (`app-release-unsigned.apk`, down from **`21 MB`** debug).
- **Verified:** Mac `swift test` — **`237 tests in 41 suites passed in 24.726s`** (`hybrid-search-latency p50=24.81ms p95=26.78ms`).

### `dd5c21c` — 2026-12-25 (`v1`) — Prompt 6 Step 1: Private files stay private
- Added `schema-v15-file-privacy`, `Engine/Search/SecretRedactor.swift`, `Engine/Search/FilePrivacy.swift`, and `Engine/MCP/AgentDataReader.swift`.
- Wired `SecretRedactor` into `ExtractionPipeline` before chunking; added `excludePrivateForAI` SQL filtering before `LIMIT` in `SearchEngine`, `HybridSearch`, `SemanticConcepts.findFileIDs`, and `UnifiedSearch`.
- Rewrote `DowseMCP/main.swift` to route exclusively through `AgentDataReader` (zero `GRDB`, SQL, or direct `UnifiedSearch`).
- Wired `Settings > Agents` toggle + confirmation dialog (`App/SettingsViews.swift`), `Hide from AI Tools` menus (`SearchPageView`, `MainWindowViews`, `CommandBar`, `DowseApp`), `markUnchecked` on watcher change (`IndexingCoordinator`), and leased `recheckExistingFilesAsync` at startup (`DowseAppState`, `CompanionServer`).
- Added `Tests/EngineTests/Step1PrivacyTests.swift` (5 tests including real built `dowse-mcp` binary, 30 secrets / 60 ordinary texts, raw DB + `-wal` byte scan).
- **Verified:** `swift test --scratch-path ~/.cache/dowse-newlook` — **237 tests in 41 suites passed in 21.281s** (`hybrid-search-latency p50=22.86ms p95=25.10ms`).

### `256bb23` — 2026-12-25 (`v1`) — Documentation deep-update
- Rewrote/expanded `AGENTS.md`, `README.md`, `Companion/README.md`, `Docs/DESIGN.md` (Section 8: v1 Design System), and `Docs/CHANGES_LOG.md` to accurately reflect `v1` architecture, migrations `schema-v1`..`schema-v14`, all REST endpoints, exact test counts, and honest remaining gaps.

### `06179c7` — 2026-12-25 (`v1`)
- **Part 10:** Added `AskEngine.stripLeadingTitle(from:fileName:)` (handles `# ` markdown line, ` — `, and `: `) + `Part10KnownFixesTests`.
- **Audit fix:** Removed `Data(contentsOf:)` and `.removeItem(` from `Engine/Search/ReceivedItemStore.swift` (changed to `migrateLegacyUploads(_ entries: [String: String])` called from `CompanionServer.swift`).
- **Part 12:** Updated `scripts/release-notarize.sh` to run `xcrun actool` → `Assets.car` and copy `Docs/brand/installer-background.png`; added `Docs/RELEASE_STEPS.md`.
- **Package.swift:** Excluded `RELEASE_STEPS.md` from `Docs` target.
- **Verified:** Mac `swift test` (232 tests in 40 suites; audits passed; isolated `hybrid-search-latency p50=20.51ms p95=21.96ms`, `Registering 10000 files stays fast` passed in `2.205s`); iOS `xcodegen` + `xcodebuild` `BUILD SUCCEEDED`; Android `testDebugUnitTest` `BUILD SUCCESSFUL in 12s` (`17/17` tests).

### `9dfe62b` — 2026-12-25 (`v1`)
- **Part 10.3:** Removed unused legacy iOS demo files `Companion/iOS/DowseCompanion.swift` and `Companion/iOS/CompanionTools.swift` (`-1030` lines).

### `194bb4f` — 2026-12-25 (`v1`)
- **Part 6:** Added `Engine/Chores/SmartRenameSuggester.swift` (grounded natural-order naming, evidence sentence, `\b\d{5,}\b` scrubbing, skips clean/sensitive/prompt-injection/rejected names, ` 2` collision suffix) + `Tests/EngineTests/Part6SmartRenameTests.swift` (30-document suite).

### `04a8d92` — 2026-12-25 (`v1`)
- **Part 5:** Added `schema-v14-received-items` migration, `Engine/Search/ReceivedItemStore.swift`, bumped `HTTPRequestParser.maxUploadBodyBytes` to 1 GB, updated `/api/upload` (507 free-space check, atomic dedupe, stale temp cleanup, async indexing, `item_received` event), fixed `/api/capture` to use `self.inboxDir`, added `Tests/EngineTests/Part5ReceivedItemsTests.swift`.

### `42babaf` — 2026-12-25 (`v1`)
- **Part 4:** Pushed `kind` (`sqlKindClause`), `folder` (`instr()`), `after`, `before` into `HybridSearch.lexicalSearch` SQL before `LIMIT`; fixed `offset` fetch window in `UnifiedSearch`; added `GET /api/filters/folders` and filter params/`hasMore`/400 guard on `GET /api/search`; added `Tests/EngineTests/Part4FilterTests.swift`.

### `9b52d19` — 2026-12-25 (`v1`)
- **Part 3:** Added `schema-v13-folder-appearance` (`collections.color`, `collections.icon`), renamed `On-the-Go` → **Important papers** (`on-the-go`) and `Code & Specs` → **Code** with `colorName`/`isPrivate`/`importantPaperFileIDs`, enriched `CollectionStore` (`updateAppearance`, `restore`), added `GET /api/folders`, `GET /api/folders/items`, and `GET /api/thumbnail` (JPEG ≤320 cached in `supportDir/thumbnails`, 404 for private/iCloud/missing).

### `e23c545` — 2026-12-25 (`v1`)
- **Part 2:** Copied `DowseGlass.swift`, `DowseMotion.swift`, `GlassFolder.swift` into `DesignSystem/Shared/` (wired into `Companion/iOS/project.yml`); copied `DowseMotion.kt` and `GlassFolder.kt` into Android; added Increase Contrast 1 pt border in `DowseGlass.swift`; updated `PrimaryGoldButtonStyle` to Capsule with `DowseMotion.press`; replaced `MobileTheme.hapticLight()` with `sensoryFeedback`.

### `8a140ea` — 2026-12-25 (`v1`)
- **Part 1:** Added `schema-v12-part1-speed` (`entity_rules_version`, `entity_source_mtime`, `startup_leases`), `tryAcquireLease`/`releaseLease`/`checkpointWAL()`, ≤100-row batched `EntityIndexer` backfills with `Task.yield()`, signal-based `IndexingCoordinator.wake()` (60s idle safety net), throttled off-main `DowseAppState.refreshStatus(throttled:)`, 64 MB `FileThumbnailLoader` cost limit, Android R8 + resource shrinking (`proguard-rules.pro`), and `Tests/EngineTests/Part1SpeedTests.swift`.

### `8e06f47` — 2026-12-25 (`v1`)
- **Part 0:** Fixed `StepAReviewTests.swift` `file_entities` column typo, silenced 7 unhandled-file warnings in `Package.swift` `Docs` target, created `Docs/V1_REPORT.md`.

### `a69bc6a` — 2026-12-25 (`v1`, cherry-picked from `app-icons` `49af027`)
- Added app icons, `MenuBarGlyph`, dark/light `Art*` SVG/vector illustrations, Android adaptive/monochrome icons (`dowse_mark.png` deleted), `Docs/design/v1/` reference screens and ready-made code, `Docs/brand/` assets, and `HELIUM_PROMPT_5.md`.

### Prior `new-look` / `round-2` commits
- `666ad79` — Align `comingUp` cap to 4 on iOS and enrich `/api/collections/items` fields.
- `850301a` — Fix Android `DowseApiClientTest.kt:79` warning, update `AGENTS.md` `gh` note, create `Docs/CHANGES_LOG.md`.
- `0e5a104` — Add deduplication tests for `documentRadar` and Android file list parsing (`17/17` Android tests).
- `667a31f` — New look: Mac, iPhone, and Android screens (`53` files, `+5166 / -1744`).
- `0a64121` — Bugs 19–21 (Mac): shelf drop file URL fallback, notification sync & no-repeat, open reminder at page.
- `72a4d9a` — Bugs 10–18 (Android): `file_paths.xml`, `PairingLink` parser & confirm, Ask `fileID`, `comingUp`, cancel download, friendly errors, disconnect clear, pairing rotation & icon.
- `cebebab` — Bugs 2–9 (iPhone): Vault privacy fix, real file export, Save to Vault, Ask `fileID` & closest, Try Again, `comingUp`, cancel search, multi-address download.
- `28edb77` — Bug 1 (Server): `/api/ask` adds `fileID` on sources and `closestFileItems`.

## Review fixes after 0dafbbb

- Password hiding: 52 new ways to write a password were tried. 32 slipped through before, 6 do now (listed in the review). Unsure cases hide the file from AI tools and keep the words. `rulesVersion` is 3, so old files are checked again.
- Upgrade: the safety copy is deleted after a good upgrade, an upgrade without a copy does not start, and only one program upgrades at a time.
- Privacy check of old files stops on a write error (full disk) and no longer repeats forever. It renews its lease.
- "Hide from AI Tools" shows the right tick in Library, Downloads and the command bar.
- `scripts/release-notarize.sh` builds the app from nothing and adds the Applications shortcut, picture and icon.
- "Check for Updates…" opens https://dowse-mac.vercel.app/.
- Mac: the page beside an answer now opens at the matching sentence. It used to scroll past it.
- Picture details such as "orientation:landscape" are no longer shown under files.
- iPhone: "Try with Sample Files" shows the app without a Mac. Search filters stay visible while you type. An answer with one source has no number.
- `scripts/release-iphone.sh`, `scripts/release-android.sh` and `Companion/store/` hold what TestFlight and the stores need.
