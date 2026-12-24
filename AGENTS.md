# Dowse — Agent & Engineering Context (`AGENTS.md`)

Complete, up-to-date engineering reference for any coding agent or contributor working on **Dowse** (`github.com/shivambhotika/local-mac-brain`).

> **Active Workspace & Branch:** `~/Developer/local-mac-brain-new-look` on branch **`v1`** (HEAD includes `app-icons` `49af027` cherry-picked as `4df2a8e`, plus v1 Parts 0–6, 10, and 12).
>
> **Do NOT touch:** `~/Desktop/local-mac-brain` (iCloud-synced), `~/Developer/local-mac-brain` (`round-2`, dirty with overlapping edits), `local-mac-brain-dowse-ui`, the installed Dowse app, port `7842`, `~/Library/Application Support/Dowse`, real user files, real iPhone, or simulators `"iPhone 17-b1"` and `"iPhone 16 Pro Max"`.

---

## 1. What Dowse Is

A free, open-source (MIT), local-first suite — **Mac app**, **companion HTTPS server** (`dowse-server`), **native iPhone app** (`DowseMobile`), **native Android app** (`com.dowsemac.companion`), **local stdio MCP server** (`dowse-mcp`), and **Browser Quick Capture extension** — that:

- Finds anything on a messy Mac (deep nested folders, CamelCase/underscore filenames, spelling variants, natural-language concept queries, and **iCloud Drive `dataless` files registered by metadata without downloading bytes**).
- Answers questions (`?` Ask) strictly with verified `[n]` citations — or abstains honestly when confidence is low.
- Strips repeated leading document titles from generated answer sentences (`AskEngine.stripLeadingTitle`) while preserving cited passages verbatim.
- Runs safe, dry-run-first, undoable file chores (`>` Do) via `ChoreExecutor` + `ActionLedger` (Trash only; never permanently deletes).
- Suggests grounded, safe filenames for messy scans/photos (`SmartRenameSuggester`) where every non-numeric word appears in the document text and sensitive IDs/numbers are scrubbed.
- Serves a pinned-HTTPS local API (`dowse-server`) over **Wi-Fi or Tailscale** with zero cloud, zero accounts, and zero telemetry.
- Exposes local indexed context to coding agents via stdio MCP (`dowse-mcp`) with `<untrusted_file_content>` framing.

---

## 2. Hard Invariants (Do Not Break)

1. **`NetworkGate` & `ActionLedger` static audits (`Tests/EngineTests/NetworkGateTests.swift`):**
   - Production sources inside `App/`, `Engine/`, `Models/`, `Actions/` **MUST NOT** import `Network` or call `URLSession`, `NWListener`, `socket(`, `String(contentsOf:)`, or `Data(contentsOf:)` outside `NetworkGate.swift`.
   - Production sources must not perform un-audited file mutations (`.removeItem(`, `.moveItem(`, etc.) outside `ActionLedger` (narrow approved exceptions: `MCPInstaller.swift` config merge and `StorageMaintenance.swift` own-storage cleanup).
   - That is why `dowse-server` lives in its own `DowseServer/` executable target.
2. **One search engine (`Engine/Search/UnifiedSearch.swift`):**
   - Mac Command Bar & Library (`DowseAppState`), phone/mobile API (`DowseServer`), and agent MCP (`DowseMCP`) all route through `UnifiedSearch`. Never re-implement duplicate search/ranking logic inside a view or surface.
3. **FTS5 explicit `AND` (`Engine/Index/SearchEngine.swift` & `HybridSearch.swift`):**
   - SQLite FTS5 rejects implicit `AND` next to parenthesized `OR` groups. Always join groups with explicit `" AND "`.
4. **Filter pushdown before `LIMIT`:**
   - Type (`UnifiedSearch.sqlKindClause`), folder (`instr(lower(f.current_path), lower(?)) > 0` so `%`, `_`, quotes, and spaces match literally), and date bounds (`modified_at >= ?` / `< ?`) must apply in SQL **before** `LIMIT`.
5. **Crash-safe embeddings (`Engine/Search/AppleNaturalLanguageEmbeddingProvider.swift`):**
   - **Never** switch back to `NLEmbedding.sentenceEmbedding` — it crashes inside CoreNLP/Montreal (`SIGABRT`) and spikes RAM past 2.5 GB. Keep cached static `NLEmbedding.wordEmbedding` (128-token cap) or a compiled Core ML `.mlmodelc` inside `~/Library/Application Support/Dowse/Models/`.
6. **Multi-process SQLite safety (`Engine/Index/BrainDatabase.swift`):**
   - Keep `configuration.busyMode = .timeout(10.0)` and guard `PRAGMA auto_vacuum = INCREMENTAL` (only execute if current value != 2).
   - Keep `DatabaseQueue` (required by `BrainDatabase.inMemory()` tests and 95 `.queue.` call sites) and run background backfills in **batches of ≤ 100 rows** with `Task.yield()` between batches + `startup_leases` cross-process lease + `checkpointWAL()`.
   - New database migrations must ALWAYS be appended after `schema-v14-received-items`. Never edit an existing migration.
7. **Privacy & test isolation:**
   - Never open, print, move, or screenshot the user's real documents (including `1Password Emergency Kit*.pdf`, `AshaVerma_Aadhar.pdf`, `GSTR3B_*.pdf`, or signing keys).
   - Always test with generated fixtures in temporary directories, a temporary `--support-dir`, and a non-7842 port (e.g. `18942`).
8. **New files build everywhere:**
   - Any Swift file shared between Mac and iOS lives in `DesignSystem/Shared/` and must compile cleanly under both `Package.swift` and `Companion/iOS/project.yml`.

---

## 3. Repository Map & Key Modules

### SwiftPM Targets (`Package.swift`, Swift 6.1, macOS 15+)
- **`DesignSystem/`**
  - `DesignSystem.swift` — core Mac colors, fonts, spacing, buttons, count formatting.
  - **`DesignSystem/Shared/`** (shared with `Companion/iOS/project.yml` → `DowseMobile`):
    - `DowseGlass.swift` — `.dowseGlass(in:interactive:)` (Liquid Glass on macOS 26 / iOS 26, `.regularMaterial` on older OS, solid with Reduce Transparency, 1 pt border with Increase Contrast) + `DowseGlassGroup` (`GlassEffectContainer`).
    - `DowseMotion.swift` — canonical timings (`press`, `quick`, `lift`, `move`, `open`, `leave`, `calm`), `step(_:)`, `dowseArrive(reduced:)`, `dowseGrow(from:reduced:)`, `DowsePressStyle`.
    - `GlassFolder.swift` — tinted glass folder tile (`FolderPaper`, `FolderBack`, private blank pages, gold due pill, hover lift, drop border).
- **`App/`** — Native macOS SwiftUI app (`Dowse.app`)
  - `DowseApp.swift` — app entry, menu bar icon (`MenuBarGlyph`), Command Bar hotkey (`⌥Space` / `⌃⌥Space`), shortcuts.
  - `DowseAppState.swift` — owns engine lifecycle, `UnifiedSearch`, throttled off-main `refreshStatus(throttled:)` (≤ every 2s while busy), change-only publishes, leased startup backfill launch (`dowse-app-<pid>`).
  - `HomeView.swift`, `SearchPageView.swift`, `DownloadsView.swift`, `ComingUpView.swift`, `MainWindowViews.swift` (`LibraryBrowserView`, Cleanup, Rules, History), `HistoryAndUndo.swift`, `SettingsViews.swift`, `PhonePairingView.swift`, `CompanionServerController.swift`, `FixtureCapture.swift`.
  - `FileThumbnail.swift` — `FileThumbnailLoader` with **64 MB `totalCostLimit`** + estimated pixel byte cost, PDF/image/video thumbnails, skips iCloud-offloaded files.
- **`AppUI/`** — Reusable Mac views (`CommandBar.swift`, `CommandBarStateViews.swift`, `SplitPreviewView.swift`, `DoEditorView.swift`, `UndoSheet.swift`, `FirstRun.swift`, `MainWindow.swift`, `SettingsNetworkView.swift`).
- **`Engine/`** — Core local-first library
  - **Database (`Engine/Index/`):**
    - `BrainDatabase.swift` — GRDB + WAL + `sqlite-vec` `vec0`, migrations `schema-v1`..`schema-v14-received-items`, `tryAcquireLease` / `releaseLease`, `checkpointWAL()`.
    - `SearchEngine.swift` — FTS5 + explicit `AND` + spelling variants + SQL `LIKE` fallback.
    - `StorageMaintenance.swift` — thumbnail LRU, snapshot expiry, `incremental_vacuum`.
  - **Search & Intelligence (`Engine/Search/`):**
    - `UnifiedSearch.swift` — single search & `browseLibrary` engine (`offset`-aware fetch window `max(limit + offset, limit) * 3`, shared `sqlKindClause` / `matchesKind`).
    - `HybridSearch.swift` — FTS5 lexical + `vec0` KNN with RRF fusion; pushes `kind`, `folder` (`instr()`), `after`, `before` into SQL **before** `LIMIT`.
    - `SemanticConcepts.swift` — concept graph, `DocumentClassifier`, `EntityExtractor`, `EntityIndexer` (`rulesVersion = 1`, incremental `entity_rules_version`/`entity_source_mtime` checks, ≤100-row batches, `backfillFromChunksAsync`, `refreshICloudCacheAsync`, leased `runStartupBackfills` with `checkpointWAL()`).
    - `SmartSpaces.swift` — built-in smart folders (`Everything`, **`Important papers`** keeping id `on-the-go`, `Receipts`, `Screenshots`, `PDFs`, `Last 7 days`, **`Code`**) with `colorName`, `isPrivate`, `essentialCategories`, `importantPaperFileIDs(database:)`.
    - `CollectionsAndShelf.swift` — `FileCollection` (with persisted `color` & `icon`), `CollectionStore` (`updateAppearance`, `restore` for Undo), `FileShelfStore`.
    - `ReceivedItemStore.swift` — durable phone-sent item ledger backed by `received_items` (atomic `INSERT OR IGNORE` on unique `upload_id`, `attachFileID`, `markSeen`, `recent`, `migrateLegacyUploads`). Audit-clean (no `Data(contentsOf:)` or `.removeItem(`).
    - `CoreMLEmbeddingProvider.swift`, `QueryRewriter.swift`, `PersonalMemoryStore.swift`, `TwoStageReranker.swift`, `ProactiveEngine.swift` (`documentRadar` deduplicates via `GROUP BY f.id`), `DatedFactExtractor.swift`, `CleanupAnalyzer.swift`.
  - **Chores (`Engine/Chores/`):**
    - `ChorePlanner.swift`, `ChoreExecutor.swift`
    - **`SmartRenameSuggester.swift`** — deterministic grounded filename suggester for messy names (`scan_0043`, `IMG_2231`, `Document (3)`, `Untitled`, `download`, `final-final-2`, random alphanumeric IDs). Natural reading-position word order, evidence sentence, scrubs `\b\d{5,}\b`, skips sensitive/recovery/password docs and prompt injections, preserves extension, ≤80 chars, ` 2` collision suffix, respects rejected names.
  - **Extraction (`Engine/Extract/`):** `ImageOCRExtractor.swift`, `PDFExtractor.swift`, `VisualTagger.swift`, `MediaTranscriber.swift`.
  - **Ask & Inference (`Engine/Ask/`, `Engine/Inference/`):** `AskEngine.swift` (strict citation & number/date verification, conflict detection, **`stripLeadingTitle(from:fileName:)`**), `AppleFoundationModelProvider.swift`.
  - **Jobs & Watch (`Engine/Jobs/`, `Engine/Watch/`):** `IndexingCoordinator.swift` (signal-based `wake()` / `waitForWorkOrTimeout(60s)` replacing 1s polling), `JobQueue.swift`, `Exclusions.swift`, `FolderWatcher.swift`.
  - **Ledger & MCP:** `ActionLedger.swift`, `MCPAuditLog.swift`, `MCPProposals.swift`.
- **`CompanionCore/`** — Foundation + CryptoKit shared library (`PairingLink`, `PairingManager`, `SessionStore`, `HTTPRequestParser` with **`maxUploadBodyBytes = 1 GB`**, `AddressPicker`).
- **`DowseServer/` (`dowse-server`)** — Standalone `Network.framework` pinned **HTTPS** server (RSA-2048 cert, `0600` permissions, `--managed` JSON-line control, Bonjour `_dowse._tcp`, chunked `Range` streaming, startup lease + stale `upload-*.tmp` cleanup + legacy `uploads.json` migration, `item_received` JSON-line events).
- **`DowseMCP/` (`dowse-mcp`)** — Read-only stdio JSON-RPC 2.0 MCP server (`search`, `ask`, `get_file_text`, `list_recent`, `get_project_context`, `propose_move`, `propose_trash`).
- **`Companion/iOS/DowseMobile/`** — Native SwiftUI iOS app (`com.dowsemac.mobile`, shares `DesignSystem/Shared/`, `sensoryFeedback`, `PrimaryGoldButtonStyle` capsule, `comingUp` cap aligned to `4`). Legacy unused demo files `DowseCompanion.swift` and `CompanionTools.swift` were removed in `475e4e7`.
- **`Companion/Android/`** — Jetpack Compose Material 3 app (`com.dowsemac.companion`), includes `DowseMotion.kt`, `GlassFolder.kt`, `VaultStore.kt`, `QrScannerScreen.kt`, release R8 (`isMinifyEnabled = true`, `isShrinkResources = true`, `proguard-rules.pro`), vector launcher/art drawables (`dowse_mark.png` deleted in `49af027`).
- **`Docs/`** — `DESIGN.md`, `V1_REPORT.md` (part-by-part checklist & test results), `CHANGES_LOG.md` (living commit log), `RELEASE_STEPS.md` (user-only steps), `design/v1/` (reference screens, `pictures.png`, ready-made code), `brand/` (installer backgrounds, store icons/banners).
- **`scripts/release-notarize.sh`** — Release build, **`xcrun actool` → `Assets.car`**, `AppIcon.icns`, `MenuBarGlyph`, optional `installer-background.png`, Hardened Runtime signing, `notarytool`, `stapler`, DMG.

---

## 4. Database Schema (`dowse.sqlite`)

| Migration | Tables / Columns | Purpose |
| --- | --- | --- |
| `schema-v1` | `granted_folders`, `volumes`, `files`, `chunks`, `chunks_fts`, `vectors` (`vec0`), `settings`, `network_events`, action ledger | Core index, FTS5 content search, 512-dim `INT8` KNN vectors, audit log |
| `schema-v2` | Action ledger extensions | Conflict-aware undo & snapshots |
| `schema-v3` | `files_fts` + AI/AD/AU triggers | Indexed filename/path FTS5 (`unicode61`) |
| `schema-v4` | `chunks.line_start`, `chunks.line_end` | Line-range citations for text/code |
| `schema-v5-semantic-intelligence` | `file_entities`, `interaction_events` | Precomputed doc categories/entities + local personal memory |
| `schema-v6-icloud-cache` | `files.is_icloud_offloaded` | Cached ubiquity status |
| `schema-v7-dated-facts` | `dated_facts`, `dated_fact_dismissals` | Verified Document Radar dates |
| `schema-v8` / `schema-v9-collections-shelf` | `collections`, `collection_items`, `shelf_items`, `suggested_rule_dismissals` | Custom folders, persistent shelf, rule dismissal memory |
| `schema-v10-date-added` | `files.added_at` | macOS Date Added for sorting/waiting |
| `schema-v11-dated-fact-snoozes` | `dated_fact_dismissals.snooze_until` | Persistent Remind Me Later snoozes |
| **`schema-v12-part1-speed`** | `files.entity_rules_version`, `files.entity_source_mtime`, `startup_leases`, `idx_files_entity_version` | Incremental entity indexing + cross-process startup backfill lease |
| **`schema-v13-folder-appearance`** | `collections.color`, `collections.icon` | Persisted custom folder color and SF Symbol icon |
| **`schema-v14-received-items`** | `received_items` (`upload_id` PK, `file_id`, `file_name`, `phone_id`, `phone_name`, `byte_size`, `received_at`, `seen`), `idx_received_items_time` | Durable dedupe ledger for files/links/notes sent from phones |

---

## 5. `dowse-server` REST API (HTTPS, Pinned Cert)

| Method & Path | Auth | Description |
| --- | --- | --- |
| `GET /api/health` | None | `{ ok, version, host, files, semanticBackend, fingerprintShort, ... }` |
| `POST /api/pair` | Pairing code | Exchanges 6-digit single-use code for Bearer token |
| `GET /api/devices`, `POST /api/devices/remove` | Bearer | List or revoke paired devices |
| `POST /api/ticket` | Bearer | Issue short-lived file ticket |
| `POST /api/upload?id=&name=` | Bearer | **1 GB limit**, checks free space (`507`), deduplicates via `received_items`, responds before async indexing, emits `item_received` JSON line, stores `X-Dowse-Device-ID`/`Name` |
| `POST /api/capture` | Localhost or Bearer | Saves note/link into **`self.inboxDir`** (no hardcoded override), records in `received_items`, emits `item_received`, indexes asynchronously |
| `GET /api/search?q=&kind=&after=&before=&folder=&offset=&limit=` | Bearer | Routes through `UnifiedSearch` / `browseLibrary`; accepts epoch `after`/`before`, folder id or watched path (400 if outside watched roots), `offset`; returns `hasMore` + `results` |
| `GET /api/filters/folders` | Bearer | Custom folders + watched folders with names and file counts |
| `GET /api/recent?kind=&limit=` | Bearer | Priority-tiered recent files |
| `POST /api/ask` | Bearer | Grounded citation-backed Q&A via `AskEngine` + `UnifiedSearch` (`fileID` on sources + `closestFileItems`) |
| `GET /api/collections` | Bearer | Custom folders (`id`, `name`, `fileCount`, `color`, `icon`) |
| `GET /api/collections/items?id=` | Bearer | Members with `fileID`, `fileName`, `path`, `ext`, `byteSize`, `modifiedAt`, `isICloudOffloaded`, `category`, `isAvailable` |
| **`GET /api/folders`** | Bearer | Ordered smart + custom folders (`Important papers`, `Receipts`, user folders, `Screenshots`, `PDFs`, `Last 7 days`, `Code`) with `kind`, `icon`, `color`, `fileCount`, `dueNote`, `isPrivate`, and up to 3 `paperIDs` (`[]` for private) |
| **`GET /api/folders/items?id=&offset=&limit=`** | Bearer | Folder contents via `UnifiedSearch.browseLibrary` with `hasMore` |
| **`GET /api/thumbnail?id=&size=`** | Bearer | Cached JPEG thumbnail (longest side ≤ 320) in `supportDir/thumbnails`; `404` for missing, iCloud offloaded, or Important papers |
| `GET /api/essentials` | Bearer | `id_proof`, `credentials`, `bank_doc`, `travel` files for offline Vault |
| `GET /api/proactive` | Bearer | `triage`, `radar`, `comingUp`, `comingUpGroups` |
| `GET /api/file/meta?id=` | Bearer | `{ fileID, category }` |
| `GET /api/file?id=&inline=&q=` | Bearer | Streams file (`HTTP 200`), or `HTTP 202` JSON for iCloud-offloaded files |
| `POST /api/event` | Bearer | Logs `{ query, fileID, action }` to `PersonalMemoryStore` |

---

## 6. Build & Test Commands

```sh
REPO=~/Developer/local-mac-brain-new-look
SCRATCH=$HOME/.cache/dowse-newlook

# Mac build + full tests (run alone for accurate timing gates)
cd "$REPO" && swift build --scratch-path "$SCRATCH"
cd "$REPO" && swift test --scratch-path "$SCRATCH"

# Timing gates in isolation
cd "$REPO" && swift test --scratch-path "$SCRATCH" --filter "HybridSearchTests|FileIdentityTests"

# iOS unsigned Simulator build
cd "$REPO/Companion/iOS" && /opt/homebrew/bin/xcodegen generate && \
  xcodebuild -project DowseMobile.xcodeproj -scheme DowseMobile \
  -destination 'generic/platform=iOS Simulator' CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=NO build

# Android unit tests & debug APK
cd "$REPO/Companion/Android" && \
  JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home \
  ANDROID_HOME=$HOME/Library/Android/sdk \
  ./gradlew --no-daemon testDebugUnitTest assembleDebug
```

---

## 7. Verified v1 Test Results (`2026-12-25`, branch `v1`)

- **Mac (`swift test`, 232 tests in 40 suites):**
  - Both static audits (`NetworkGate`, `ActionLedger`): **PASSED** (after fixing `ReceivedItemStore.swift` to avoid `Data(contentsOf:)` and `.removeItem(`).
  - New v1 suites (`Part1SpeedTests`, `Part4FilterTests`, `Part5ReceivedItemsTests`, `Part6SmartRenameTests`, `Part10KnownFixesTests`): **ALL PASSED**.
  - Timing gates in isolation: `hybrid-search-latency` **`p50=20.51ms`, `p95=21.96ms` (`n=50`)**, `Registering 10000 files stays fast`: **PASSED (`2.205s` total)**.
  - `Eval harness`: `top5=187/200 (93.5%)`, `ask: cite=33/35 (94.3%), uncited-violations=0`, `ask-abstain: 15/15 (100%)`, `do: 28/30 (93.3%), out-of-scope=0`, `search-p50=1.25ms`, `p95=1.48ms`.
- **iOS (`xcodegen` + `xcodebuild` unsigned Simulator):** **`BUILD SUCCEEDED`**.
- **Android (`./gradlew testDebugUnitTest`):** **`BUILD SUCCESSFUL in 12s`**, **17/17** unit tests passed (`DowseApiClientTest`: 9, `VaultAndHomeTest`: 8), zero Kotlin warnings.

---

## 8. Honest Current Gaps / Remaining v1 Work

See [Docs/V1_REPORT.md](V1_REPORT.md) for the exact item-by-item matrix:
- **Mac UI rewrites:** `LibraryBrowserView` split + `GlassFolder` tiles, inline New Folder rename, folder context menus, drag-drop `NSHapticFeedbackManager.alignment`, multi-select bar; filter chips (`Type`, `Date`, `Folder`) + `ArtNothingFound`; Command Bar two-piece glass capsule resizing; Downloads "Better name" + Smart Rename sheet; Home "From your phone" live card.
- **Phone extensions & UI:** iOS `DowseShare` target + App Group + shared Keychain migration + background `URLSession`; Android `ShareActivity` + WorkManager; phone-side thumbnail cache (32 MB RAM / 100 MB disk, clear on Disconnect); filter bottom sheets; replacing Android `material-icons-extended` with 18 vector icons.
- **Live visual & release verification:** Interactive walkthroughs + dark/light screenshots vs `Docs/design/v1/screens/` on Mac, iPhone simulator, and Android emulator; 20k-file live idle-CPU & table-size report; unsigned DMG smoke test; CI workflow phone builds; store screenshots; VoiceOver/TalkBack audit.
- **User-only signing/release steps:** See [Docs/RELEASE_STEPS.md](RELEASE_STEPS.md) (`gh` CLI is installed at `/opt/homebrew/bin/gh`).

---

## 9. Living Commit Log

- Update [Docs/CHANGES_LOG.md](Docs/CHANGES_LOG.md) every time you write and commit new code: record the commit hash, summary of changes, verification commands/results, and any remaining gaps or conflicts.
