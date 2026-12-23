# Dowse Round 4 — Part 1 Review Fixes & Part 2 Report

Branch: `round-2`
- **Part 1 review fixes commit:** `ba7cabf` (`Round 4 (Part 1 review fixes): shelf rename/drag/multi-select, daily rule snooze, nil file_id lookup, real source folder, grid missing, added_at migration, HybridSearch batching, setup Cancel`)
- **Part 2 commit:** committed separately right after this report update.

## 1. Not finished / not checked

- **Real window screenshots (`screencapture` after clicking through `/tmp/DowseTest.app`):** Not captured in this session. The signed temporary app `/tmp/DowseTest.app` (`com.dowse.test-round4`) launched cleanly with `--storage-root /tmp/dowse-r4-test-data`, but starts as a menu-bar accessory with `0` open windows until activated from the menu bar or `⌥Space`, and this shell lacks interactive GUI / Screen Recording access to drive clicks and capture real windows for all 5 setup steps, denied/skipped folders, Inbox pairing sheet, and a date opened at the right page in dark & light.
- **Notifications permission & delivery (`2.2`):** Notifications are off by default and no document names are posted anywhere; interactive macOS notification center settings toggle was not added in this pass.
- **Live press-the-shortcut listener (`2.1` step 3):** Step 3 registers the chosen shortcut and lets the user confirm with **Test Shortcut** (green `"Shortcut worked"` badge) or switch shortcuts; automatic global hotkey interception inside the modal sheet itself is not yet wired.
- **Auto-close pairing sheet on real phone (`2.3`):** Verified in code (`onChange(of: state.companionServer.justConnectedDeviceName)` closes the sheet, and `onDismiss` calls `cancelPairing()`), not tested with a physical iPhone in this run.

## 2. Part 1 Review Fixes (Committed in `ba7cabf`)

| # | Fix | Verification |
|---|---|---|
| 1 | **Shelf Rename** opens `DoChoreEditor` with current names ready to edit instead of `addSuffix("")`; every shelf action shows errors both inline in the popover and via `.alert` if the popover closed. | Built cleanly in `App/MainWindowViews.swift`. |
| 2 | **Rule suggestion daily snooze & deterministic tie-break:** `Not Now` sets `suggestedRuleNotNowUntil` in SQLite `settings` via `database.setSetting(...)`, hiding **all** new suggestions for 24h (also after DB reopen); equal counts break deterministically by signature. | `Round4Part1Tests.reviewFixesRuleSuggestions` passed. |
| 3 | **Move lookup with `file_id = nil`:** `RuleSuggestionEngine.buildMoveRecords` joins `files` by `e.file_id`, `destination_path`, OR `source_path`; `front-1..3.jpg` with `id_proof` produce no suggestion; never sets `Contains` to `"invoice receipt"`. | `Round4Part1Tests.reviewFixesRuleSuggestions` passed. |
| 4 | **Real source folder + live preview list:** `RuleSuggestion.sourceFolder` comes from `e.source_path`; `RulesView` shows matching files and skipped protected count live inside the draft card before **Save Rule**. | `Round4Part1Tests.reviewFixesRuleSuggestions` passed. |
| 5 | **Library grid missing files & context menu:** Added `"Not available"` + **Remove** and matching right-click menu (`Add to Shelf`, `Remove from Collection`) to `LibraryBrowserView` grid cards. | Built cleanly in `App/MainWindowViews.swift`. |
| 6 | **Cleanup totals exclude `Keep`:** `Findings.totalReclaimableBytes`, `DuplicateGroup.reclaimableBytes`, tile counts/totals, and sidebar `reclaimableText` exclude `.keep` verdict files. | `Round4Part1Tests.reviewFixCleanupTotalsExcludeKeep` passed. |
| 7 | **`schema-v10-date-added` migration:** Added `added_at REAL` to `files`, populated from `URLResourceKey.addedToDirectoryDateKey` (fallback: first-seen timestamp) with `COALESCE` preservation; used by Cleanup & Inbox cooldown and `"Added"` labels. | `Round4Part1Tests.reviewFixAddedAtCooldown` passed. |
| 8 | **`JobQueueTests.excludedEvents`:** Now allows only the watched root path itself (fails on any `.git` or `.git/config` event). | `JobQueueTests.excludedEvents` passed (`3.530s`). |
| 9 | **`HybridSearch` N+1 fix:** Replaced per-row `SELECT ... WHERE c.id = ?` loop in `HybridSearch.swift` with one batched `WHERE c.id IN (...)` query without relaxing any test threshold. | `HybridSearchTests` passed even during a concurrent `dowse-server` build. |
| 10 | **Shelf polish:** Drag-to-shelf (`.onDrop`), multi-select `"Add N to Shelf"`, auto-hide `"0 on shelf"` once **Keep on Shelf** expires, and `NSAlert` warning before moving a protected file from the shelf. | Built cleanly in `App/MainWindowViews.swift`. |
| 11 | **Skipped protected count inside rule preview sheet:** Shown in an amber banner inside `DoEditorView`'s sheet above the file list. | Built cleanly in `App/MainWindowViews.swift`. |
| 12 | **No DB reads in Cleanup body:** Cached `cachedProtectedFolders` in `@State` loaded in `refresh()`. | Built cleanly in `App/MainWindowViews.swift`. |
| 13 | **Run Setup Again Cancel button:** Opens setup without clearing `hasCompletedFirstRun` first; pressing **Cancel** keeps all folders/settings and `hasCompletedFirstRun = "1"` untouched. | Built cleanly in `AppUI/FirstRun.swift`, `App/HistoryAndUndo.swift`, `App/DowseApp.swift`, `App/SettingsViews.swift`. |

## 3. Part 2 Status

| Item | Status | Summary | Proof |
|---|---|---|---|
| **2.1** First-time setup (5 steps) | **Partly done** | Upgraded `FirstRunView` + `FirstRunContainer` to 5 steps: (1) Folders (no scan yet), (2) Access check with real item counts + **Open System Settings / Try Again / Skip** for denied folders, (3) Privacy & shortcut with confirmation badge, (4) Phone reusing `PhonePairingView` + **Not Now**, (5) Try it live search with example queries from indexed files. Step persists in DB (`firstRunStep`). | `Round4Part2Tests.onboardingStepPersistence` passed (steps 1–5 reopen). Real window screenshots & live hotkey intercept not checked. |
| **2.2** Coming Up | **Partly done** | Added migration `schema-v11-dated-fact-snoozes` (`snooze_until REAL`); added **Remind Me Later** (`Tomorrow`, `Next week`, `1 week before`) in Inbox; clicking a Coming Up row/Open opens `SplitPreviewView` inside Dowse at `pageNumber` with `fact.sentence` highlighted; `DowseAppState.refreshStatus()` refreshes dates when new/changed files are indexed; added `DatedFactStore.facts(forNaturalQuery:)` for `"what expires soon"` / `"bills due this month"`. | `Round4Part2Tests.datedFactSnoozeAndNaturalQuery` passed. Notification UI toggle not added yet. |
| **2.3** Phone pairing sheet on Mac | **Partly done** | Verified `220×220` QR on white, `cancelPairing()` on early dismiss, and added auto-close when `justConnectedDeviceName != nil`. | Built cleanly; physical iPhone pairing not tested in this session. |

## 4. Exact Test & Build Results

- **Part 1 fix targeted run:** `swift test --filter "Round4Part1Tests|HybridSearchTests|JobQueueTests"` — initial run caught `settings` raw SQL write in `RuleSuggestionEngine.dismiss` (fixed to use `database.setSetting`); re-run: `Round4Part1Tests` **10/10 passed in 0.170s**.
- **Full suite WITH concurrent separate build (`dowse-server` in `/tmp/dowse-concurrent-build`):**
  - `swift test --no-parallel --scratch-path ~/.cache/dowse-build` → **208 tests in 33 suites passed in 39.273s (0 failures)**.
  - `CONCURRENT_BUILD_EXIT=0 TEST_EXIT=0`.

## 5. Steps only you can do

1. Open `/tmp/DowseTest.app` with `--storage-root /tmp/dowse-r4-test-data` from your desktop, activate it from the menu bar, and capture real window screenshots in dark & light for:
   - All 5 setup steps (incl. a denied and skipped folder),
   - Inbox **Connect** pairing sheet (and closing early / finishing pairing),
   - Coming Up row clicked open at the right page with **Remind Me Later**,
   - Part 1 review checks (Shelf Rename, Not Now daily snooze, Library grid missing file, Rule preview skipped banner, Setup Cancel).
2. Confirm whether to proceed to **Part 3 (iPhone)**.
