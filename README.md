# Dowse

A free, open-source, local-first suite for **Mac, iPhone, and Android** that finds anything on your Mac, answers questions with verified citations, keeps folders tidy, and runs file chores safely — all on-device with zero cloud, zero accounts, and zero telemetry.

## Get it

Download it from **https://dowse-mac.vercel.app**.

| App | Version | Needs |
| --- | --- | --- |
| Mac | 1.1.1 | macOS 15 or later, on an Apple chip or Intel |
| iPhone | 1.0.0 | iOS 17 or later, through TestFlight |
| Android | 1.0.0 | Android 8 or later |

On Intel Macs, Dowse answers questions by quoting your files, because Apple's on-device AI does not run there. Everything else works the same way.

## Documentation Map

- **[AGENTS.md](AGENTS.md)** — Start here. What has shipped, which folder and branch to use, rules, code map, database, privacy, server API, tests, releases, the website and what is left.
- **[Docs/INTEL_TEST.md](Docs/INTEL_TEST.md)** — 15-minute checklist for a real Intel Mac.
- **[Docs/CHANGES_LOG.md](Docs/CHANGES_LOG.md)** — Living commit-by-commit change log.
- **[Docs/DESIGN.md](Docs/DESIGN.md)** — Design system, Liquid Glass, motion timings, glass folders, artwork catalog, and accessibility rules.
- **[Docs/RELEASE_STEPS.md](Docs/RELEASE_STEPS.md)** — Numbered release, signing, notarization, App Group, and device-testing steps.
- **[Companion/README.md](Companion/README.md)** — Companion server, iPhone (`DowseMobile`), and Android setup and API overview.

## What's in it

- **Mac App (Apple chips and Intel, macOS 15+)**
  - **Tier 0 (`FoundationModels` on macOS 26+, Apple chips only):** On-device Apple Intelligence for grounded `?` Ask and `>` Do parsing, with deterministic extractive fallback on macOS 15+.
  - **Tier 1 (`NaturalLanguage`):** Crash-safe `NLEmbedding.wordEmbedding` (128-token cap) vectors in `sqlite-vec` (`vec0`), or optional local Core ML `.mlmodelc` weights.
  - **On-device OCR & Speech:** PDFKit (per-page extraction + scanned-PDF Vision OCR fallback), single-pass Vision OCR (`VNRecognizeTextRequest` + barcode/QR + image classification), Apple Speech transcription, and hardware-accelerated HEIC (`ImageIO`).
  - **Command Bar (`⌥Space` / `⌃⌥Space`):** Live hybrid search (`FTS5` + `vec0` with RRF fusion), filter chips (`kind:`, `in:`, date ranges), gold highlights, `Space` split preview (`PDFView` + `QLPreviewView`), `?` Ask with verified `[n]` citations and leading-title stripping (`AskEngine.stripLeadingTitle`), and `>` Do dry-run chores through `ActionLedger` with `⌘Z` undo.
  - **Main Window:** Home, Search, Library, Downloads, Coming Up (Document Radar with snooze/dismiss), Clean Up (SHA-256 duplicates, old installers, old screenshots — Trash only), Rules, History (conflict-aware undo sheet), and tabbed Settings (Folders, AI & Models, Shortcuts, Phone pairing QR, Agents/MCP, Storage, Network).
  - **Grounded Smart Rename Engine (`SmartRenameSuggester`, no screen yet):** Detects messy filenames (`scan_0043`, `IMG_2231`, `Document (3)`, `Untitled`, `final-final-2`, random IDs), suggests natural-order names grounded strictly in the file's text, scrubs IDs/long numbers, skips sensitive/recovery docs, ignores prompt injection, and appends ` 2` on collisions.
  - **Speed & Reliability (Part 1):** Incremental `entity_rules_version` / `entity_source_mtime` tracking, ≤100-row batched startup backfills with yielding, cross-process `startup_leases`, signal-based `IndexingCoordinator` wake (60s idle fallback), throttled off-main `refreshStatus`, 64 MB Mac thumbnail cache, and `PRAGMA wal_checkpoint(TRUNCATE)`.
  - **Privacy from AI tools:** passwords and keys are removed before indexing, and private papers are hidden from connected AI apps unless you allow them.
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
SCRATCH=$HOME/.cache/dowse-build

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

## Status (2026-12-27)

- **Mac 1.1.1:** all 262 tests pass on Apple chips, though speed tests can go over their limits when the Mac is busy. On Intel, tested under Rosetta, everything passes except two speed limits. Not yet tried on a real Intel Mac: [Docs/INTEL_TEST.md](Docs/INTEL_TEST.md) is the checklist.
- **iPhone and Android 1.0.0:** unchanged in Mac 1.1.
- **Not in these versions:** sending files from a phone to the Mac, suggested names for messy files, glass folders in the Library, iPad and Android tablet layouts.

[AGENTS.md](AGENTS.md) has the full list of what is done, what is not and how to test and release.

## What this app can ever contact

Dowse is local-first and default-deny: all networking in `App/`, `Engine/`, `Models/`, and `Actions/` goes through `NetworkGate`, the kill switch persists across launches, and `file://` reads are never gated. The only remote hosts Dowse can ever contact (only on explicit user action, all logged in Settings → Network):

- **huggingface.co** — optional one-time download of semantic search model weights.
- **github.com** — optional update checks.

No analytics, no telemetry, no account, no cloud AI.

## License

MIT — see [LICENSE](LICENSE). Vendored dependencies keep their own licenses in `Vendor/grdb-vector/`.
