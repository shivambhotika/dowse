# Dowse: project guide for agents and contributors (`AGENTS.md`)

Read this first. It is the single up-to-date description of **Dowse** (`github.com/shivambhotika/dowse`): what it is, what has shipped, where the code is, what must not break, how to test, how to release and what is left. Last checked against the code on **2026-12-28**, at version **1.1.2**.

If another document disagrees with this one, trust this one, then the code. Section 12 says which documents are current and which are only history.

---

## 0. Start here

### What has shipped

| App | Version | How people get it | State on 2026-12-28 |
| --- | --- | --- | --- |
| Mac | **1.1.2** (build 132), one file for Apple chips and Intel, macOS 15+ | DMG on https://dowse-mac.vercel.app | Live, signed and approved by Apple |
| iPhone | 1.0.0 (build 118), iOS 17+, iPhone only | TestFlight, public link on the website | Live. The build stops working about 2027-03-25, so a newer one is needed before then |
| Android | 1.0.0 (code 1), Android 8+ | APK on the website | Live. Not tried on a real phone by us |

There is no Mac App Store version, no Google Play version and no Homebrew package. The phone apps did not change in 1.1, so they stay at 1.0.0.

### Where everything is

One folder, one branch: `~/Developer/dowse`, branch `main`, the same as `github.com/shivambhotika/dowse`. The Mac app, both phone apps, the browser extension, the website and the documents are all in it.

| Place | What it is |
| --- | --- |
| `App`, `AppUI`, `Engine`, `Actions`, `Models`, `DesignSystem`, `CompanionCore` | The Mac app and shared code |
| `DowseServer`, `DowseMCP` | The two helper programs that ship inside the Mac app |
| `Companion/` | iPhone app, Android app, browser extension, store text |
| `website/` | https://dowse-mac.vercel.app |
| `Docs/` | Current guides. `Docs/history/` holds old plans, reports and prompts |
| `private/` | The owner's plans for later versions. Git ignores it, so it is never uploaded |
| Tags `v1.0.0`, `v1.1.1`, `v1.1.2` | The code of those releases |

The project was called "Local Mac Brain" at first, and its folder and repository were `local-mac-brain` until 2026-12-27. On that day the history was rewritten to remove private details from an old test, so commit ids from before then no longer match. The old history is in `~/Developer/Dowse-Release/backup-2026-12-27/`. **Never push that backup.**

The repository is **public**. Do not commit real names of files, papers, people or accounts. Use made-up ones.

Keep the project out of Desktop and Documents. iCloud syncs them, which breaks git and SwiftPM.

### Rules for anyone working here

1. **Never open, print, copy or screenshot the owner's real files.** That includes the 1Password Emergency Kit, Aadhar and GSTR PDFs, and signing keys. Names, sizes and HTTP status are fine. Test with made-up files.
2. **Never touch the live setup:** the installed Dowse app, port `7842`, `~/Library/Application Support/Dowse`, the owner's iPhone, or the simulators "iPhone 17-b1" and "iPhone 16 Pro Max". A release build of the Mac app opens the owner's real data, so do not launch it to test. Use another port and a temporary `--support-dir`, `--inbox-dir` and `--db`.
3. **Never enter, ask for or print passwords or keys.** The owner types them.
4. **Never weaken, skip or delete a test to make it pass.**
5. **Commit only what you were asked to, and push, publish, sign or deploy only with the owner's yes.**
6. **Disk space is tight.** Check `df -h /System/Volumes/Data` first and stop below 3 GB free. A universal release needs about 1 GB of build files.
7. **Write for people.** Text in the app, on the website and in messages to the owner uses short, plain words.
8. **Report honestly.** Say what was not tested. "Tested under Rosetta" is not "tested on Intel".

### Who does what

The owner decides and does anything that needs their Apple account. Gemini (through Google Helium) has built most app features from the prompts in `Docs/history/prompts/`. Claude Code has written the prompts, checked the work, built the website and done the signing and releases.

---

## 1. What Dowse Is

A free, open-source (MIT), local-first suite — **Mac app**, **companion HTTPS server** (`dowse-server`), **native iPhone app** (`DowseMobile`), **native Android app** (`com.dowsemac.companion`), **local stdio MCP server** (`dowse-mcp`), and **Browser Quick Capture extension** — that:

- Finds anything on a messy Mac (deep nested folders, CamelCase/underscore filenames, spelling variants, natural-language concept queries, and **iCloud Drive `dataless` files registered by metadata without downloading bytes**).
- Answers questions (`?` Ask) strictly with verified `[n]` citations — or abstains honestly when confidence is low.
- Strips repeated leading document titles from generated answer sentences (`AskEngine.stripLeadingTitle`) while preserving cited passages verbatim.
- Runs safe, dry-run-first, undoable file chores (`>` Do) via `ChoreExecutor` + `ActionLedger` (Trash only; never permanently deletes).
- Has an engine for grounded, safe filenames for messy scans/photos (`SmartRenameSuggester`, no screen yet) where every non-numeric word appears in the document text and sensitive IDs/numbers are scrubbed.
- Serves a pinned-HTTPS local API (`dowse-server`) over **Wi-Fi or Tailscale** with zero cloud, zero accounts, and zero telemetry.
- Exposes local indexed context to coding agents via stdio MCP (`dowse-mcp`) with `<untrusted_file_content>` framing, and keeps private files out of it (section 5).

**Built but not reachable by people yet:** `SmartRenameSuggester` has no screen. The server accepts uploads, folder lists and thumbnails, but neither phone app calls those addresses. See section 10.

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
   - New database migrations must ALWAYS be appended after `schema-v16-privacy-hardening`. Never edit an existing migration, because it has already run on people's Macs.
   - Upgrades are guarded: a file lock lets one program upgrade at a time, a safety copy (`.pre-upgrade-backup`) is made first, the upgrade does not start if that copy cannot be made, and the copy is deleted after success. `SafeUpgradeTests` covers this.
7. **Privacy & test isolation:**
   - Never open, print, move, or screenshot the user's real documents (including `1Password Emergency Kit*.pdf`, identity papers, `GSTR3B_*.pdf`, or signing keys).
   - Always test with generated fixtures in temporary directories, a temporary `--support-dir`, and a non-7842 port (e.g. `18942`).
8. **New files build everywhere:**
   - Any Swift file shared between Mac and iOS lives in `DesignSystem/Shared/` and must compile cleanly under both `Package.swift` and `Companion/iOS/project.yml`.
9. **Private files stay private from AI tools:**
   - `dowse-mcp` reads the index only through `Engine/MCP/AgentDataReader.swift`. Never give it another way in.
   - Secrets are removed by `SecretRedactor` **before** text is split, indexed or turned into vectors. If you change its rules or `FilePrivacy`, raise `FilePrivacy.rulesVersion` so old files are checked again.
10. **Both Mac chip types (since 1.1):**
   - `Dowse`, `dowse-mcp` and `dowse-server` must all contain `arm64` and `x86_64`. The release script stops if one is missing.
   - Never assume Apple Intelligence exists. Ask `AppleFoundationModelsSupport.isAvailable`, and always keep the path that answers by quoting files.
   - Do not use an Apple-chip-only API or library without a tested fallback for Intel.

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
  - `HomeView.swift`, `SearchPageView.swift`, `DownloadsView.swift`, `ComingUpView.swift`, `LibraryBrowserView.swift`, `MainWindowViews.swift` (Cleanup, Rules, History), `HistoryAndUndo.swift`, `SettingsViews.swift`, `PhonePairingView.swift`, `CompanionServerController.swift`, `FixtureCapture.swift`.
  - `FileThumbnail.swift` — `FileThumbnailLoader` with **64 MB `totalCostLimit`** + estimated pixel byte cost, PDF/image/video thumbnails, skips iCloud-offloaded files.
- **`AppUI/`** — Reusable Mac views (`CommandBar.swift`, `CommandBarStateViews.swift`, `SplitPreviewView.swift`, `DoEditorView.swift`, `UndoSheet.swift`, `FirstRun.swift`, `MainWindow.swift`, `SettingsNetworkView.swift`).
- **`Engine/`** — Core local-first library
  - **Database (`Engine/Index/`):**
    - `BrainDatabase.swift` — GRDB + WAL + `sqlite-vec` `vec0`, migrations `schema-v1`..`schema-v16-privacy-hardening`, guarded upgrades, `tryAcquireLease` / `releaseLease`, `checkpointWAL()`.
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
  - **Ask & Inference (`Engine/Ask/`, `Engine/Inference/`):** `AskEngine.swift` (strict citation & number/date verification, conflict detection, **`stripLeadingTitle(from:fileName:)`**), `AppleFoundationModelProvider.swift` (also holds `AppleFoundationModelsSupport`: `isRealIntelMac()`, the wording for each chip and macOS version, and the one `isAvailable` check used by Ask, `QueryRewriter` and `RuleCompiler`).
  - **Jobs & Watch (`Engine/Jobs/`, `Engine/Watch/`):** `IndexingCoordinator.swift` (signal-based `wake()` / `waitForWorkOrTimeout(60s)` replacing 1s polling), `JobQueue.swift`, `Exclusions.swift`, `FolderWatcher.swift`.
  - **Privacy (`Engine/Search/`):** `SecretRedactor.swift` (removes keys, tokens and labelled passwords), `FilePrivacy.swift` (decides which files AI tools may not see). See section 5.
  - **Ledger (`Engine/Ledger/`):** `ActionLedger.swift`, the only way files are moved or put in the Trash.
  - **MCP (`Engine/MCP/`):** `AgentDataReader.swift` (the single door for AI tools), `MCPAuditLog.swift`, `MCPProposals.swift`.
  - **Network (`Engine/NetworkGate/`, `Engine/Network/`):** `NetworkGate.swift`; `UpdateConfig.swift` holds the website address that "Check for Updates…" opens in the browser. The app never checks by itself.
- **`CompanionCore/`** — Foundation + CryptoKit shared library (`PairingLink`, `PairingManager`, `SessionStore`, `HTTPRequestParser` with **`maxUploadBodyBytes = 1 GB`**, `AddressPicker`).
- **`DowseServer/` (`dowse-server`)** — Standalone `Network.framework` pinned **HTTPS** server (RSA-2048 cert, `0600` permissions, `--managed` JSON-line control, Bonjour `_dowse._tcp`, chunked `Range` streaming, startup lease + stale `upload-*.tmp` cleanup + legacy `uploads.json` migration, `item_received` JSON-line events).
- **`DowseMCP/` (`dowse-mcp`)** — Read-only stdio JSON-RPC 2.0 MCP server (`search`, `ask`, `get_file_text`, `list_recent`, `get_project_context`, `propose_move`, `propose_trash`).
- **`Companion/iOS/DowseMobile/`** — Native SwiftUI iOS app (`com.dowsemac.mobile`, shares `DesignSystem/Shared/`, `sensoryFeedback`, `PrimaryGoldButtonStyle` capsule, `comingUp` cap aligned to `4`). Legacy unused demo files `DowseCompanion.swift` and `CompanionTools.swift` were removed in `9dfe62b`.
- **`Companion/Android/`** — Jetpack Compose Material 3 app (`com.dowsemac.companion`), includes `DowseMotion.kt`, `GlassFolder.kt`, `VaultStore.kt`, `QrScannerScreen.kt`, release R8 (`isMinifyEnabled = true`, `isShrinkResources = true`, `proguard-rules.pro`), vector launcher/art drawables (`dowse_mark.png` deleted in `49af027`).
- **`Docs/`** — `DESIGN.md`, `V1_REPORT.md` (part-by-part checklist & test results), `CHANGES_LOG.md` (living commit log), `RELEASE_STEPS.md` (user-only steps), `design/v1/` (reference screens, `pictures.png`, ready-made code), `brand/` (installer backgrounds, store icons/banners).
- **`Actions/`, `Models/`, `Evals/`** — small shared action types, the model provider protocol, and the quality test set (made-up files with known right answers).
- **`Vendor/grdb-vector/`** — vendored GRDB with `sqlite-vec`. Nothing is downloaded during a build.
- **`Companion/store/`** — TestFlight and store text and pictures.
- **`Companion/iOS/ShareExtension/`, `Companion/iOS/Shared/`** — early code for sharing files to the Mac. Not part of any build target.
- **`scripts/release-iphone.sh`, `scripts/release-android.sh`** — TestFlight upload and signed APK (section 8).
- **`scripts/release-notarize.sh`** — Universal release build (each chip built separately, joined with `lipo`), **`xcrun actool` → `Assets.car`**, `AppIcon.icns`, `MenuBarGlyph`, optional `installer-background.png`, Hardened Runtime signing, `notarytool`, `stapler`, DMG.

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
| `schema-v8-dated-fact-scans` | `dated_fact_scans` | Remembers which files were already checked for dates |
| `schema-v9-collections-shelf` | `collections`, `collection_items`, `shelf_items`, `suggested_rule_dismissals` | Custom folders, persistent shelf, rule dismissal memory |
| `schema-v10-date-added` | `files.added_at` | macOS Date Added for sorting/waiting |
| `schema-v11-dated-fact-snoozes` | `dated_fact_dismissals.snooze_until` | Persistent Remind Me Later snoozes |
| **`schema-v12-part1-speed`** | `files.entity_rules_version`, `files.entity_source_mtime`, `startup_leases`, `idx_files_entity_version` | Incremental entity indexing + cross-process startup backfill lease |
| **`schema-v13-folder-appearance`** | `collections.color`, `collections.icon` | Persisted custom folder color and SF Symbol icon |
| **`schema-v14-received-items`** | `received_items` (`upload_id` PK, `file_id`, `file_name`, `phone_id`, `phone_name`, `byte_size`, `received_at`, `seen`), `idx_received_items_time` | Durable dedupe ledger for files/links/notes sent from phones |
| `schema-v15-file-privacy` | `file_privacy` (`is_private`, `reason`, `rules_version`, `user_override`) | Whether AI tools may see each file. Unchecked counts as private |
| `schema-v16-privacy-hardening` | `file_privacy.had_redacted_secret`, `received_items.status` | Remembers that a secret was removed; uploads are `pending` until the file is safely saved |

Version 1.1 added no migration. The database file is the same on both chip types.

---

## 5. Privacy from AI tools

A person may connect an AI app to `dowse-mcp`. That app may send what it reads to its own company, so Dowse decides what it can see.

1. **Secrets are removed on the way in.** `SecretRedactor` looks at the whole text. A sure secret becomes `••••` and the file is marked private. If it is unsure, the text stays and the file is marked private. Ordinary text is left alone. A match is never logged.
2. **Files are marked private** (`FilePrivacy`, rules version 3) when they are in the category `id_proof`, `credentials`, `bank_doc`, `tax_return` or `travel`, when their text has at least two strong signs of such a paper, or when a secret was found. A file that has not been checked yet counts as private.
3. **The person's choice always wins** ("Hide from AI Tools", stored in `user_override`) and survives moves and renames.
4. **`AgentDataReader` applies this on every call.** Search, Ask, recent files and project context leave private files out in SQL before `LIMIT`. Reading or proposing a change to one gives the same answer as a file that does not exist. The log keeps only a count.
5. The setting **Settings, Agents, "Let AI tools read private files"** is off by default and is read again on every call.

The person still sees all their files on the Mac and on paired phones. Known limit: 6 of 52 unusual ways to write a password that were tried in review still slip through.

`dowse-mcp` tools: `search`, `ask`, `get_file_text`, `list_recent`, `get_project_context`, `propose_move`, `propose_trash`. The last two only make a suggestion that the person approves in the app.

---

## 6. `dowse-server` REST API (HTTPS, Pinned Cert)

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

Start options: `--port`, `--support-dir`, `--inbox-dir`, `--db`, `--managed` (JSON lines on stdin and stdout, as the Mac app uses it). Always pass all four paths and ports when testing, or it uses the real data.

The `version` in `/api/health` is `2.0.0`. That is the version of this interface, not of the app.

---

## 7. Build and test

```sh
REPO=$HOME/Developer/dowse
ARM=$HOME/.cache/dowse-build-arm64
X86=$HOME/.cache/dowse-build-x86_64
cd "$REPO"

# Apple chip: build and run everything. Run it alone, because some tests measure speed.
swift build --build-tests --arch arm64 --scratch-path "$ARM"
swift test --skip-build --arch arm64 --scratch-path "$ARM"

# Only some suites
swift test --arch arm64 --scratch-path "$ARM" --filter "IntelSupportTests|B7UploadFaultTests"

# Intel: build
swift build --build-tests --arch x86_64 --scratch-path "$X86"
```

### Running the Intel tests on an Apple chip Mac

`swift test --arch x86_64` fails, because Apple's test helper runs as `arm64` and cannot load an Intel bundle. This small program loads the bundle instead. It needs Rosetta.

```sh
cat > "$TMPDIR/run-tests.c" <<'C'
#include <dlfcn.h>
#include <stdio.h>
int main(int c, char **v) {
  void *h = dlopen(v[1], RTLD_LAZY | RTLD_FIRST);
  if (!h) { puts(dlerror()); return 2; }
  int (*m)(int, char **) = dlsym(h, "main");
  return m ? m(c, v) : 3;
}
C
clang -arch x86_64 "$TMPDIR/run-tests.c" -o "$TMPDIR/run-tests"
D="$(xcode-select -p)/Platforms/MacOSX.platform/Developer"
DYLD_FRAMEWORK_PATH="$D/Library/Frameworks:$D/Library/PrivateFrameworks" DYLD_LIBRARY_PATH="$D/usr/lib" \
  "$TMPDIR/run-tests" "$X86/debug/"*.xctest/Contents/MacOS/DowsePackageTests --testing-library swift-testing
```

Under Rosetta one or two speed tests can fail (`Hybrid search meets p50 and p95 budgets`, `Registering 10000 files stays fast`). That is the cost of imitating the chip. Any other failure is real.

### Phones

```sh
# iPhone, simulator, unsigned
cd "$REPO/Companion/iOS" && /opt/homebrew/bin/xcodegen generate && \
  xcodebuild -project DowseMobile.xcodeproj -scheme DowseMobile \
  -destination 'generic/platform=iOS Simulator' CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=NO build

# Android
cd "$REPO/Companion/Android" && \
  JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home \
  ANDROID_HOME=$HOME/Library/Android/sdk \
  ./gradlew --no-daemon testDebugUnitTest assembleDebug
```

### Last results (2026-12-28, `4dcf968`)

| Check | Result |
| --- | --- |
| Apple chip, all 264 tests | All passed on a quiet Mac. Speed tests can go over their limits while other programs are busy |
| Intel under Rosetta, all tests | 262 of 264. The two failures were speed: 10,000 files in 2.26 s against 2 s, and search at 58 ms against 35 ms |
| Intel, phone server, upgrade and wording tests again (`8013f22`) | 10 of 10, using the Intel server |
| Search speed on the test set, Apple chip | p50 22.8 ms, p95 24.0 ms |
| Phone apps | Not rebuilt for 1.1. Android last had 17 of 17 tests passing for 1.0 |

The quality test set last gave: right file in the top five 187 of 200, right citation 33 of 35, no uncited claims, honest "I don't know" 15 of 15, chores 28 of 30. It gave the same numbers on both chip types.

### Traps

- **Know which program a test started.** The server test once looked in a fixed list of folders and found the Apple chip server during an Intel run, so the pass meant nothing. It now uses the server built beside the test bundle. Do the same for any test that starts a program.
- **Signing can stop and wait without a message.** macOS may show a password window for the signing key. If the release sits at "Signing", look for that window. Only the owner types there.
- Claude Code's command sandbox blocks `swift build`, `codesign`, `notarytool`, the Keychain and `vercel`. Run those outside it.
- In zsh, quote patterns: `--include='*.swift'`.

---

## 8. Release

[Docs/RELEASE_STEPS.md](Docs/RELEASE_STEPS.md) has every step. In short:

- **Mac:** commit, then run `scripts/release-notarize.sh release` with `IDENTITY` set. It builds both chips, joins them, signs, sends the app and then the DMG to Apple, and attaches Apple's approval to each. Then `website/publish.sh mac <file>` and `vercel deploy --prod`.
- **iPhone:** `scripts/release-iphone.sh upload`, then TestFlight review.
- **Android:** `scripts/release-android.sh release`, then `website/publish.sh android <file>`.

**Version numbers live in:** `VERSION` in `scripts/release-notarize.sh`, `project.yml` and `DowseMCP/main.swift` (Mac); `Companion/iOS/project.yml` (iPhone); `Companion/Android/app/build.gradle.kts` (Android). The build number is the number of commits.

**Where things are kept**

| Thing | Place |
| --- | --- |
| Approved Mac files | `~/Developer/Dowse-Release/final/`. `Dowse-1.1.2.dmg` is 22,029,248 bytes, SHA-256 `e3fae48bf8b62f0b7638007288988c87262f6b0d5ae67d16e5a3cd39fcc63d8f`. `Dowse-1.1.1.dmg` is 22,024,398 bytes, SHA-256 `853d868769de797344494f57c8557d55dd6acc1bb24e49081ede1a242113d817`. `Dowse-1.1.0.dmg` is 20,846,296 bytes, SHA-256 `d2f448b3f2a132cba3d13f318db34bba9cb3be9f414fdc63817df9869a356f13` |
| Not approved, never publish | the older `Dowse-1.0.0-arm64.dmg` directly in `~/Developer/Dowse-Release/` |
| Mac signing certificate | login Keychain, "Developer ID Application", team `24Z2B23848`, ends 2028-01-24 |
| Apple notary login | Keychain profile `dowse-notary` |
| Android key | `~/Developer/Dowse-Release/dowse-android.p12`, with a copy in `~/Documents/dowse/`. Password in the Keychain item "Dowse Android signing". **Never make a new one:** people could no longer update the app |
| iPhone app | App Store Connect app `6852025271`, bundle `com.dowsemac.mobile` |

Never sign with the certificate "Apple Distribution: another developer". It belongs to someone else.

---

## 9. Website

- Live at https://dowse-mac.vercel.app, hosted on Vercel. Plain HTML, CSS and JavaScript in `website/`. There is no build step.
- `site.js` starts with `LINKS`. An empty link shows "Coming soon". Do not edit it by hand: `publish.sh` checks that Apple approved a DMG, or that an APK has the real key, before it copies the file and sets the link.
- `vercel.json` sets a strict content policy, so nothing can load from another site.
- After every deploy, download the file from the live site and compare its SHA-256 with the original.
- "Check for Updates…" in the Mac app opens this address, so it must keep working.

---

## 10. What is not done

**Phone access**
- Since 1.1.2 it comes back when Dowse opens, but only if "Keep phone access on" (Settings, Phone, Advanced) is on. That switch is off at first, and connecting a phone does not turn it on. Not tried with a real phone.

**Not checked in 1.1.1**
- The speed fixes were measured on made-up libraries, not on the owner's real files. The first start after an update can still be busy while `dowse-server` finishes its one-time work.
- The real sidebar was not seen, because the test renderer draws it as a white block.

**Not checked in 1.1**
- Nobody has run it on a real Intel Mac. Everything on Intel was tested under Rosetta. [Docs/INTEL_TEST.md](Docs/INTEL_TEST.md) is a 15-minute checklist for a person who has one.
- The main window of the release build was not opened in testing, because it would use the owner's real data.
- One Intel run printed an Apple framework message (`E5RT ... Weights are not set for given kernel`) while tests passed. It may be Rosetta only. If pictures are not recognised on a real Intel Mac, start there.

**Built in the engine, with no screen yet**
- Better names for messy files (`SmartRenameSuggester`).
- Phone uploads, folder lists and thumbnails: the server has them, the phone apps do not use them.
- `GlassFolder` tiles are in `DesignSystem/Shared` but the Library does not use them.

**Licences**
- The licence notices of other people's code are on the website and in the repository. The Mac app has its own copy since 1.1.2. The Android app does not show them yet.

**Other gaps**
- iPad and Android tablets are not supported.
- Real iPhone and Android phones have not been through a full walk: connect, search, ask, open a file, save to the Vault, open it offline.
- Meaning-based search uses Apple's word vectors. A stronger optional model works only if a compiled `.mlmodelc` is placed in `~/Library/Application Support/Dowse/Models/`.
- Files that are only in iCloud can be found by name, not by content.
- Speech in audio files becomes searchable only if macOS allows on-device speech for that language.
- VoiceOver and TalkBack have not been fully checked.
- Android still uses the large `material-icons-extended` package.

---

## 11. What comes next

The owner's order, decided on 2026-12-25: first cover more devices without losing features, then version 1.5.

1. Finish 1.0 and 1.1: try every app on real devices. The iPhone public link opened on 2026-12-27.
2. iPad and Android tablets: written up in `private/TABLETS_LATER.md` (on the owner's Mac only). Not scheduled.
3. **1.5:** Share to Dowse from the phone, better file names, glass folders, more features and a proper redesign.
4. Windows and Linux: not decided.

A TestFlight build stops working 90 days after upload, so build 118 needs a newer one before about 2027-03-25.

---

## 12. Which documents to trust

| Document | State |
| --- | --- |
| `AGENTS.md` (this file) | Current. Update it with every release |
| [README.md](README.md) | Current, short, for visitors |
| [CHANGELOG.md](CHANGELOG.md), [PRIVACY.md](PRIVACY.md), [SECURITY.md](SECURITY.md), [CONTRIBUTING.md](CONTRIBUTING.md) | Current, for the public |
| [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) | Current. Update it, and `website/licenses.html`, whenever a library is added or removed |
| [Docs/RELEASE_STEPS.md](Docs/RELEASE_STEPS.md) | Current |
| [Docs/INTEL_TEST.md](Docs/INTEL_TEST.md) | Current |
| [Docs/CHANGES_LOG.md](Docs/CHANGES_LOG.md) | Current log of commits, newest first |
| [Companion/README.md](Companion/README.md) | Good for phone and server details |
| [Docs/DESIGN.md](Docs/DESIGN.md), `Docs/design/v1/` | The intended look. Not every screen has it yet |
| [Docs/DECISIONS.md](Docs/DECISIONS.md), [Docs/PRODUCT_DECISIONS.md](Docs/PRODUCT_DECISIONS.md) | Why things are the way they are |
| `Docs/history/PRD.md`, `SPEC.md`, `PRODUCT.md`, `BUGS.md` | History. Early plans, not a list of what exists |
| `Docs/history/V1_REPORT.md`, `ROUND_*_REPORT.md`, `prompts/` | History. Old reports and instructions. Do not follow them as tasks |

**After any change:** add the commit, what changed, how it was checked and what was not checked to [Docs/CHANGES_LOG.md](Docs/CHANGES_LOG.md). After a release, also update sections 0, 7 and 10 here.
