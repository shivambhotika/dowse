# Dowse Round 4 — Part 2 Review Fixes Report

Branch: `round-2`
Scope: Fixed the 16 Part 2 review items only. Did **not** start Part 3.

## Not checked in the app
- This shell lacks interactive GUI clicking / Screen Recording permission, so none of the UI flows were clicked or screenshotted inside a running app window. Every UI-only item below is marked **not checked in the app** rather than done. Logic covered by Swift tests is verified below.

## Summary of all 16 items

| # | Item | Status | What changed | Proof |
|---|---|---|---|---|
| 1 | Onboarding loses folder choices on quit | Logic done / **not checked in the app** | Added `OnboardingFolderSnapshot` + `OnboardingStateStore` (`firstRunFoldersJSON` + `firstRunStep`). Persists path, ticked, skipped, custom folders. `finish()` watches only ticked `.accessible` folders; re-checks access on reopen. | `Round4Part2Tests.onboardingFoldersPersistAcrossReopen` passed. |
| 2 | Step 5 reopen indexing & dynamic example searches | Implemented / **not checked in the app** | Reopening at step 5 runs `checkAllFolders(startIndexingAfter: onCancel == nil)` so indexing starts for first-time setup; `exampleQueries` refreshes on `state.searchableCount` changes. | Built cleanly in `App/HistoryAndUndo.swift`. |
| 3 | Keep skipped folder visible with Undo Skip | Implemented / **not checked in the app** | Access step shows `folders.filter { $0.isIncluded || $0.accessStatus == .skipped }` with **Undo Skip** button that re-checks access and persists. | Built cleanly in `AppUI/FirstRun.swift` and `App/HistoryAndUndo.swift`. |
| 4 | Run Setup Again starts with currently watched folders; no changes until Open Dowse; untick stops watching | Implemented / **not checked in the app** | When `onCancel != nil`, loads `state.storedFolders`, skips `startSelectedFolderIndexing()` on step 5, skips `persistOnboarding()`, and `finish()` removes any previously-watched folder no longer ticked/accessible. | Built cleanly in `App/HistoryAndUndo.swift`. |
| 5 | Real shortcut test in Step 3 | Implemented / **not checked in the app** | Removed the **Test Shortcut** button. Added `AppServices.isTestingShortcut` + `.dowseShortcutTested` in `App/DowseApp.swift`; pressing the real global shortcut while step 3 is open marks `"Shortcut worked"` (only when `hotkeyConflict == nil`) without opening Command Bar. | Built cleanly in `App/DowseApp.swift`, `AppUI/FirstRun.swift`, `App/HistoryAndUndo.swift`. |
| 6 | Rule suggestion without limiting condition | Done | Added `docCategory: String?` to `RuleSuggestion` and `CompiledRule`; `RuleSuggestionEngine` refuses to suggest if both `sharedKeyword` and `docCategory` are nil; `RulesView` displays `Document type:` chip and filters SQL by `file_entities.category`. | `Round4Part2Tests.categoryRuleAndDontSuggestDailyWait` passed (`amazon-1.pdf`, `uber-2.pdf`, `electricity.pdf` keep `docCategory == "invoice_receipt"` and `sharedKeyword == nil`). |
| 7 | `Don't Suggest Again` waits until next day | Done | `RuleSuggestionEngine.dismiss` sets `suggestedRuleNotNowUntil = nowTs + 86_400` for both `not_now` and `dont_suggest`. | `Round4Part2Tests.categoryRuleAndDontSuggestDailyWait` passed. |
| 8 | Dates extracted right after text is saved | Done | Added `DatedFactStore.refreshFile(id:)`, called in `ExtractionPipeline.swift` immediately after chunks save, posting `dowse.datesUpdated`; `InboxView` refreshes Coming Up on that notification. | `Round4Part2Tests.refreshFileAndClassifyImmediately` passed. |
| 9 | Document types classified right after text is saved | Done | Added `EntityIndexer.classifyFile(id:)` (checks filename + saved chunk text), called in `ExtractionPipeline.swift` immediately after chunks save. | `Round4Part2Tests.refreshFileAndClassifyImmediately` passed (`scan_999.pdf` with passport text → `id_proof`). |
| 10 | Command Bar natural date queries | Logic done / **not checked in the app** | Wired `DatedFactStore.facts(forNaturalQuery:)` into `DowseAppState.search()`; `"bills due this month"` uses the exact calendar month; normal searches like `"invoice acme"` return empty. | `Round4Part2Tests.naturalDateQueriesStrict` and `datedFactSnoozeAndNaturalQuery` passed. |
| 11 | Highlight date sentence on PDF page itself | Implemented / **not checked in the app** | Passed `highlightText: snippet` to `PDFJumpPreview` in `AppUI/SplitPreviewView.swift` using `PDFDocument.findString(...)` + `pdfView.highlightedSelections`. | Built cleanly in `AppUI/SplitPreviewView.swift`. |
| 12 | Backfill `added_at` for existing rows & update on move | Done | Added `FileIdentityStore.backfillAddedAt(batchSize: 200)` (invoked asynchronously at startup) and updated `added_at` when a file's parent folder changes on move. | `Round4Part2Tests.backfillAddedAtPopulatesExisting` passed. |
| 13 | Library cards & list rows draggable to shelf | Implemented / **not checked in the app** | Added `.onDrag` returning `NSItemProvider(object: url as NSURL)` on both Library grid cards and list rows. | Built cleanly in `App/MainWindowViews.swift`. |
| 14 | Inbox pairing sheet observes controller directly & shows Connected ~2s | Implemented / **not checked in the app** | Extracted `InboxPhonePairingSheet` with `@ObservedObject var controller: CompanionServerController`, showing `"Connected to <name>"` for 2 seconds before calling `onClose()`. | Built cleanly in `App/MainWindowViews.swift`. |
| 15 | Remind Me Later menu accessibility | Implemented / **not checked in the app** | Flattened `Remind tomorrow`, `Remind next week`, and `Remind 1 week before` directly into the row `Menu` (removed nested submenu). | Built cleanly in `App/MainWindowViews.swift`. |
| 16 | Notifications setting | Implemented / **not checked in the app** | Added **Notifications** section in `FoldersSettingsTab`: `Notify about upcoming dates` (off by default) and separate `Show document names in notifications` toggle (off by default, disabled when notifications off). | Built cleanly in `App/SettingsViews.swift`. |

## Test & build results
- Full suite (`swift test --no-parallel --scratch-path ~/.cache/dowse-build`): **213 tests in 33 suites** — 212 passed, 1 fixture date in `Round4Part2Tests.datedFactSnoozeAndNaturalQuery` (`2026-12-23 + 10 days = 2027-01-02`, caught by the new strict calendar-month filter; updated fixture to `+5 days = 2026-12-28`).
- Re-run `Round4Part2Tests`: **7/7 passed in 0.114s**.
- All targets (`Engine`, `AppUI`, `App`, `DowseMCP`, `DowseServer`, `Actions`, `Evals`) build cleanly.
