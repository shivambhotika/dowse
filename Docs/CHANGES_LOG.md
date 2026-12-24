# Dowse Changes & Commit Log

Living log of code changes, commits, verification status, and open items.
**Rule:** Update this file every time code is written and committed (see [AGENTS.md](../AGENTS.md)).

## Current Repo State (2026-12-25)

- **Active worktree:** `~/Developer/local-mac-brain-new-look`
- **Branch:** `new-look`
- **Disk free:** ~140 MiB (`df -h ~` dropped further from 1.0 GiB; something outside this task is consuming space). Still too low for `swift build`, `swift test`, Android emulator, or a new iOS simulator.
- **Unfinished verification:**
  - Step 2 (Mac `swift build`, `swift test`, live/fixture visual checks) — blocked by disk space.
  - Step 3 (`dowse-server` on port `18942`) — blocked by Step 2.
  - Step 4 (Android emulator dark/light visual checks) — blocked by disk space.
  - Step 5 (iPhone simulator build/tests/visual checks) — blocked by disk space.
  - Step 6 (Final all-platform re-run and screenshots) — blocked by Steps 2–5.

## Known Conflicts & Misalignments

| Area | Details | Status |
|---|---|---|
| Duplicate dirty worktree | `~/Developer/local-mac-brain` (`round-2`, `a0c90fd`) has 26 modified files + 3 untracked items (`QrScannerScreen.kt`, `DowseMobileTests/`, `.ios-build/`), overlapping with `24bdb63` on `new-look`. Left untouched. | Needs user decision (skipped by user) |
| `comingUp` Home cap | iOS (`DowseCompanionClient.swift:517`) capped at 3 even though `HomeTabView.swift` renders hero + 3 following (4). Aligned to `list.prefix(4)` to match Android (`minOf(4, list.length())`). | Fixed |
| `/api/collections/items` fields | Server now includes `path`, `ext`, `byteSize`, `modifiedAt`, `isICloudOffloaded`, and `category` (matching `/api/file/meta`). | Fixed |
| `AGENTS.md` stale note | Previously claimed `gh` CLI was not installed; `/opt/homebrew/bin/gh` is installed. | Fixed in `3ddb101` |
| `DowseApiClientTest.kt:79` | Compiler warning: `out.parentFile.mkdirs()` nullable receiver. | Fixed in `3ddb101` |

## Commit History (Most Recent First)

### Current commit (`new-look`)
- Aligned iOS `fetchComingUp()` cap to `4` (`DowseCompanionClient.swift:517`) to match `HomeTabView.swift` (hero + 3 following) and Android (`DowseApiClient.kt:324`).
- Enriched `/api/collections/items` in `DowseServer/CompanionServer.swift` with `path`, `ext`, `byteSize`, `modifiedAt`, `isICloudOffloaded`, and `category` (from `file_entities` `doc_type`, falling back to `SemanticConcepts.classify`).
- **Detailed audit clean:** zero `fatalError`/`try!`/`as!` added in `a0c90fd..HEAD`; zero emoji in Swift/Kotlin UI files; zero empty catch blocks in Android; zero `TODO`/`FIXME`/`HACK` in diff.
- **Not compiled yet (disk at 140 MiB free):** `CompanionServer.swift` and `DowseCompanionClient.swift` changes need `swift build` / `xcodebuild` once disk space is freed.

### `3ddb101` — 2026-12-25 (`new-look`)
- Fixed nullable receiver warning (`out.parentFile?.mkdirs()`) in `Companion/Android/app/src/test/java/com/dowsemac/companion/DowseApiClientTest.kt`.
- **Verified:** Android `./gradlew --no-daemon testDebugUnitTest` — **BUILD SUCCESSFUL** in 8s, zero Kotlin warnings (`17/17` tests).
- Updated `AGENTS.md` to reflect `/opt/homebrew/bin/gh` is installed and require updating `Docs/CHANGES_LOG.md` on every code commit.
- Created `Docs/CHANGES_LOG.md`.
- Removed stale `/tmp/dowse-*` temp files and logs (~305 MB freed).

### `d594b7d` — 2026-12-25 (`new-look`)
- Added Swift test `documentRadarDeduplicatesMultipleMonths` in `Tests/EngineTests/StepAReviewTests.swift`.
- Extracted `internal fun parseFileRows(...)` in `Companion/Android/app/src/main/java/com/dowsemac/companion/DowseApiClient.kt` and added `duplicateFileIDsCollapseToOneRow` in `Companion/Android/app/src/test/java/com/dowsemac/companion/VaultAndHomeTest.kt`.
- **Verified:** Android `./gradlew --no-daemon testDebugUnitTest assembleDebug` — **BUILD SUCCESSFUL**, `17/17` unit tests passed (`DowseApiClientTest`: 9, `VaultAndHomeTest`: 8).
- **Not yet run:** Swift test `documentRadarDeduplicatesMultipleMonths` (blocked by disk space).

### `24bdb63` — 2026-12-24 (`new-look`)
- Saved all new-look Mac, iPhone, and Android screens (`53` files, `+5166 / -1744`).
- Includes `PROACTIVE` `documentRadar` `GROUP BY f.id` fix, Android `distinctBy { it.fileID }`, iOS `fetchEssentials()` dedupe, and Android bottom bar `tonalElevation = 0.dp`.

### Prior `round-2` milestones (already in `new-look` history)
- `a0c90fd` — Bugs 19–21 (Mac): shelf drop file URL fallback, notification sync & no-repeat, open reminder at page.
- `7c4a681` — Bugs 10–18 (Android): `file_paths.xml`, `PairingLink` parser & confirm, Ask `fileID`, `comingUp`, cancel download, friendly errors, disconnect clear, pairing rotation & icon.
- `cf074b6` — Bugs 2–9 (iPhone): Vault privacy fix, real file export, Save to Vault, Ask `fileID` & closest, Try Again, `comingUp`, cancel search, multi-address download.
- `600940d` — Bug 1 (Server): `/api/ask` adds `fileID` on sources and `closestFileItems`.
- `27960f4` — Round 4 (Part 4): Android theme, ViewModel, separate screens, Material icons, edge-to-edge, friendly errors, unit tests.
- `3b7996b` — Round 4 (Part 3): native iPhone Search, Ask, Vault, Settings screens using `MobileTheme`.
- `4742b8c` — Round 4 (Step A): setup reopen checks, preserve ticked folders, `EntityIndexer` precision, local notifications, strict date queries, multi-row shelf drag.
