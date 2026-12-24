# Dowse

A free, open-source, local-first suite for **Mac, iPhone, and Android** that finds anything on your Mac, answers questions with verified citations, keeps folders tidy, and runs file chores safely — all on-device with zero cloud, zero accounts, and zero telemetry.

## Documentation Map

- **[AGENTS.md](AGENTS.md)** — Complete engineering context, hard invariants, module map, SQLite schema (`schema-v1`..`schema-v14`), full REST API contract, and build commands.
- **[Docs/V1_REPORT.md](Docs/V1_REPORT.md)** — Part-by-part Dowse v1 progress matrix, exact test numbers, and remaining work.
- **[Docs/CHANGES_LOG.md](Docs/CHANGES_LOG.md)** — Living commit-by-commit change log.
- **[Docs/DESIGN.md](Docs/DESIGN.md)** — Design system, Liquid Glass, motion timings, glass folders, artwork catalog, and accessibility rules.
- **[Docs/RELEASE_STEPS.md](Docs/RELEASE_STEPS.md)** — Numbered release, signing, notarization, App Group, and device-testing steps.
- **[Companion/README.md](Companion/README.md)** — Companion server, iPhone (`DowseMobile`), and Android setup and API overview.

## What's built on branch `v1`

- **Mac App (Apple Silicon, macOS 15+)**
  - **Tier 0 (`FoundationModels` on macOS 26+):** On-device Apple Intelligence for grounded `?` Ask and `>` Do parsing, with deterministic extractive fallback on macOS 15+.
  - **Tier 1 (`NaturalLanguage`):** Crash-safe `NLEmbedding.wordEmbedding` (128-token cap) vectors in `sqlite-vec` (`vec0`), or optional local Core ML `.mlmodelc` weights.
  - **On-device OCR & Speech:** PDFKit (per-page extraction + scanned-PDF Vision OCR fallback), single-pass Vision OCR (`VNRecognizeTextRequest` + barcode/QR + image classification), Apple Speech transcription, and hardware-accelerated HEIC (`ImageIO`).
  - **Command Bar (`⌥Space` / `⌃⌥Space`):** Live hybrid search (`FTS5` + `vec0` with RRF fusion), filter chips (`kind:`, `in:`, date ranges), gold highlights, `Space` split preview (`PDFView` + `QLPreviewView`), `?` Ask with verified `[n]` citations and leading-title stripping (`AskEngine.stripLeadingTitle`), and `>` Do dry-run chores through `ActionLedger` with `⌘Z` undo.
  - **Main Window:** Home, Search, Library, Downloads, Coming Up (Document Radar with snooze/dismiss), Clean Up (SHA-256 duplicates, old installers, old screenshots — Trash only), Rules, History (conflict-aware undo sheet), and tabbed Settings (Folders, AI & Models, Shortcuts, Phone pairing QR, Agents/MCP, Storage, Network).
  - **Grounded Smart Rename Engine (`SmartRenameSuggester`):** Detects messy filenames (`scan_0043`, `IMG_2231`, `Document (3)`, `Untitled`, `final-final-2`, random IDs), suggests natural-order names grounded strictly in the file's text, scrubs IDs/long numbers, skips sensitive/recovery docs, ignores prompt injection, and appends ` 2` on collisions.
  - **Speed & Reliability (Part 1):** Incremental `entity_rules_version` / `entity_source_mtime` tracking, ≤100-row batched startup backfills with yielding, cross-process `startup_leases`, signal-based `IndexingCoordinator` wake (60s idle fallback), throttled off-main `refreshStatus`, 64 MB Mac thumbnail cache, and `PRAGMA wal_checkpoint(TRUNCATE)`.
- **Shared v1 Look & Motion (`DesignSystem/Shared/` + Android)**
  - `DowseGlass.swift` (Liquid Glass on macOS 26 / iOS 26, material fallback, Reduce Transparency solid panel, Increase Contrast 1 pt border), `DowseMotion.swift` / `DowseMotion.kt`, `GlassFolder.swift` / `GlassFolder.kt`.
  - App icons, `MenuBarGlyph`, and `Art*` vector illustrations across Mac, iPhone, Android, and Browser Extension.
- **Companion HTTPS Server (`dowse-server`)**
  - Pinned self-signed HTTPS over Wi-Fi or Tailscale, single-use pairing codes, Bonjour `_dowse._tcp`, chunked `Range` streaming, `GET /api/folders`, `GET /api/folders/items`, `GET /api/thumbnail` (JPEG ≤320, 404 for private/iCloud/missing), `GET /api/filters/folders`, SQL-pushed `/api/search` filters (`after`, `before`, `folder`, `offset`, `hasMore`), durable `received_items` ledger for `/api/upload` (1 GB limit, 507 free-space check, atomic dedupe, async indexing) and `/api/capture` (uses configured `inboxDir`).
- **Native Companion Apps (`Companion/iOS/DowseMobile`, `Companion/Android`)**
  - Live pinned-HTTPS Search, Ask (with `fileID` sources & closest files), Home (`comingUp` aligned to 4), encrypted offline **Vault** (Face ID / biometrics), QR + manual pairing, Android R8 + resource shrinking enabled for release builds.
- **Local Read-Only MCP Server (`dowse-mcp`)**
  - Stdio JSON-RPC 2.0 MCP server scoped strictly to Dowse's local SQLite index with `<untrusted_file_content>` framing.

## Build, test, and run

> **Tip:** Keep the repo outside iCloud-synced `Desktop`/`Documents` so SwiftPM and `git` aren't slowed down by iCloud Drive locks.

```sh
SCRATCH=$HOME/.cache/dowse-newlook

# Mac build & full test suite (run alone for accurate timing gates)
swift build --scratch-path "$SCRATCH"
swift test --scratch-path "$SCRATCH"

# Timing gates in isolation
swift test --scratch-path "$SCRATCH" --filter "HybridSearchTests|FileIdentityTests"

# iOS unsigned Simulator build
cd Companion/iOS && xcodegen generate && \
  xcodebuild -project DowseMobile.xcodeproj -scheme DowseMobile \
  -destination 'generic/platform=iOS Simulator' CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=NO build

# Android unit tests & debug APK
cd Companion/Android && \
  JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home \
  ANDROID_HOME=$HOME/Library/Android/sdk \
  ./gradlew --no-daemon testDebugUnitTest assembleDebug
```

## Verification snapshot (`2026-12-25`, branch `v1`)

- **Mac (`swift test`, 232 tests in 40 suites):**
  - Static audits (`NetworkGate`, `ActionLedger`): **passed**.
  - New v1 suites (`Part1SpeedTests`, `Part4FilterTests`, `Part5ReceivedItemsTests`, `Part6SmartRenameTests`, `Part10KnownFixesTests`): **all passed**.
  - Isolated timing gates: `hybrid-search-latency` **`p50=20.51ms`, `p95=21.96ms` (`n=50`)**, `Registering 10000 files stays fast` **passed** (`2.205s`).
  - `Eval harness`: `top5=187/200 (93.5%)`, `ask: cite=33/35 (94.3%), uncited-violations=0`, `ask-abstain: 15/15 (100%)`, `do: 28/30 (93.3%), out-of-scope=0`, `search-p50=1.25ms`, `p95=1.48ms`.
- **iOS (`xcodegen` + `xcodebuild` unsigned Simulator):** **`BUILD SUCCEEDED`**.
- **Android (`./gradlew testDebugUnitTest`):** **`BUILD SUCCESSFUL in 12s`**, **17/17** unit tests passed (`DowseApiClientTest`: 9, `VaultAndHomeTest`: 8), zero Kotlin warnings.
- **Still pending before public launch:** UI screen rewrites (`LibraryBrowserView` glass folders, filter chip sheets, `DowseShare` / `ShareActivity` extensions), interactive simulator/emulator screenshot comparisons, and signing/notarization (see [Docs/V1_REPORT.md](Docs/V1_REPORT.md) and [Docs/RELEASE_STEPS.md](Docs/RELEASE_STEPS.md)).

## What this app can ever contact

Dowse is local-first and default-deny: all networking in `App/`, `Engine/`, `Models/`, and `Actions/` goes through `NetworkGate`, the kill switch persists across launches, and `file://` reads are never gated. The only remote hosts Dowse can ever contact (only on explicit user action, all logged in Settings → Network):

- **huggingface.co** — optional one-time download of semantic search model weights.
- **github.com** — optional update checks.

No analytics, no telemetry, no account, no cloud AI.

## License

MIT — see [LICENSE](LICENSE). Vendored dependencies keep their own licenses in `Vendor/grdb-vector/`.
