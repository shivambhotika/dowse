# Dowse round 3: finish round 2

You are continuing **Dowse** in `~/Developer/local-mac-brain`, on the branch `round-2`. Never edit the copy on the Desktop. Build on the existing code. Do not start over and do not add features that are not listed here.

Round 2 was checked against the code. The tests pass and the apps build, but much of the work has no screen, so I cannot use it. This round connects it, fixes the bugs and finishes the design.

Work through the phases in order without waiting for me. Commit after each phase. If you run low on context, stop at the end of a phase and say which one is next.

## What "Done" means

An item is **Done** only when all three are true:

1. I can reach it by clicking or tapping from the app's normal start screen.
2. You ran the app, used the feature, and saw the result.
3. There is a test, or a screenshot in `Docs/design/round-3/`, that proves it.

If only the engine code or a database table exists, the item is **Not done**. If you built it but could not run it, it is **Partly done**. Never write "Done" with a note that the screen is pending.

## Rules

1. `UnifiedSearch` is the only search engine.
2. Moves, renames and Trash go through `ChoreExecutor` / `ActionLedger`: preview first, Trash only, with undo.
3. `App/`, `Engine/`, `Models/` and `Actions/` must not use `Network`, `URLSession`, sockets, `Data(contentsOf:)` or `String(contentsOf:)`. Do not weaken the audit tests.
4. Write an explicit `AND` between FTS5 groups. Never use `NLEmbedding.sentenceEmbedding`. Keep `busyMode = .timeout(10.0)`.
5. No cloud, accounts, telemetry or paid services.
6. Database changes are new migrations after `schema-v9-collections-shelf`. Never edit an old one.
7. My installed Dowse may be running on port 7842. Do not stop it, replace it, or write to `~/Library/Application Support/Dowse`. Test with another port and temporary `--db`, `--support-dir` and `--inbox-dir` folders.
8. Never print the contents of my documents, tokens or keys. Screenshots use made-up files only.
9. Keep slow work off the main thread.
10. New files must build with both `Package.swift` and `project.yml`.
11. Do not push, open a PR, merge or install anything over my current apps.
12. Do not build group approval of AI agent changes.

**Look and wording:** use `DesignSystem` on the Mac. Gold is only for matches, citations, active filters, modes and undoable primary actions. Green is positive, amber is a suggestion or conflict, red is destructive. Write short, plain sentences. Never show words such as token, TLS, pinned, latency, host or index, except under "Advanced".

---

## Phase 0: set up safe testing

- Run `git status`. The only expected change is this file, `HELIUM_PROMPT_3.md`. Commit it. If there is anything else, stop and tell me.
- Run all Swift tests. The starting point is 196 passing.
- Find out how to run the Mac app without touching my real data. `App/FixtureCapture.swift` already seeds made-up files and saves screenshots with `-fixtureMode`. Confirm that it uses a temporary database. If the normal app cannot use a temporary folder, add a Debug-only launch option for that.
- Extend the screenshot tool as you add screens, so every new Mac screen can be captured in dark and light.

---

## Phase 1: fix the broken things first

### 1.1 iPhone: the Scan button may never appear
`PairingViews.swift` shows Scan QR Code only when `DataScannerViewController.isAvailable` is true. That is false until camera access is allowed, and nothing asks for it.
- Decide whether to show the button from `isSupported` only.
- When I tap it, call `AVCaptureDevice.requestAccess(for: .video)`, then open the scanner.
- If access is denied, explain it and offer **Open Settings** and **Enter Code Instead**. Check again when I come back to the app.
- Add a torch button and a clear frame. For a wrong QR, say "That isn't a Dowse code" and keep scanning.
- After a scan or a camera link, ask only "Connect to <Mac name>?". Do not show the fingerprint there.

### 1.2 iPhone: Settings cannot be opened
`SettingsTabView` exists but nothing links to it, so I cannot disconnect.
- Add a gear button on Search that opens Settings.
- Settings has: My Mac (name, connected or last seen), How It Works, Remove Saved Files, Disconnect, and Advanced (addresses, fingerprint).
- Disconnect asks whether to keep saved Vault files, then returns to the Welcome screen.

### 1.3 Android: QR pairing does not exist
In `MainActivity.kt`, opening a `dowse://pair` link shows "Connect to <Mac>?", but OK only closes the box. There is no scanner.
- Make the button **Connect** and really pair with the address, secret and fingerprint in the link. Show progress, success and errors. Follow the iPhone's `client.pair(using:)`.
- Add an in-app QR scanner that does not need Google Play services, for example CameraX with ZXing. Ask for the camera when I tap Scan. Handle denied access, wrong codes, torch and Enter Code Instead.
- Links must work when the app is closed and when it is already open. Rotation must not pair twice.

### 1.4 Mac: "Connect" in Inbox seems to do nothing
In `App/MainWindowViews.swift`, `phoneBanner` only calls `startPairing()`. The QR is only in Settings.
- Open a sheet with `PhonePairingView` and start pairing there. Close it after success. Stop pairing if I close it early.

### 1.5 Mac: failed approvals look successful
In `App/SettingsViews.swift`, the message colour checks `hasPrefix("Failed")`, but the messages now start differently. Use `isErrorStatus` for the colour and an icon. Do the same check in any other place that picks a colour from message text.

### 1.6 Date scanning can run forever
`DatedFactStore.refreshAll` repeats until nothing is waiting. If saving keeps failing, it never ends. Stop when a batch makes no progress, and try again later. Also run it after new or changed files are read, not only at launch. Test both.

### 1.7 Dates sent to phones
`GET /api/proactive` uses `upcoming()`, where very old dates can hide upcoming ones. Send the same Overdue, Next 30 days and Later groups as the Mac. Return the Mac's friendly location too, so phones never show full paths.

**Checklist**
- [ ] iPhone Simulator: Settings opens and Disconnect works
- [ ] iPhone: the camera request, the denied state and Open Settings work, as far as Simulator allows. Real scan listed for me
- [ ] Android emulator: a real `dowse://pair` link from a test server pairs, with the app closed and open
- [ ] Mac: Connect in Inbox shows a QR
- [ ] A failed approval is red and stays in the list
- [ ] Tests for a failed save during date scanning and for the grouped dates

---

## Phase 2: connect safer cleanup

`Engine/Search/CleanupSafety.swift` has rules and tests, but no screen or feature uses it.

### 2.1 "Why?" on each cleanup item
File: `LiveCleanupView` in `App/MainWindowViews.swift`.
- Show the verdict on each row: **Safe to remove**, **Look first** or **Keep**.
- **Why?** expands to show what it is, where it came from (site name only), when it was added, and what happens if it goes. Leave out facts Dowse does not know.
- Do this for duplicates, similar files, installers and old screenshots.
- `explain` currently judges sensitive files by name only. Also use the saved document category, so an ID called `scan_004.pdf` is never "Safe to remove".
- Nothing is ticked in advance. "Keep" items cannot be ticked by Select All.

### 2.2 Honest space numbers
- Use `reclaimableBytes` for the total, so files that share storage are not counted.
- When the real number cannot be known, say "Up to 240 MB".
- Keep "Space is freed when you empty the Trash".

### 2.3 Protected folders and new files
- Settings > Folders: add **Protected Folders** with Add Folder and Remove, and **Wait before suggesting new files** with Off, 1, 3 and 7 days. Use `SafetySettingsStore`.
- Add **Protect This Folder** to the file action menu.
- Cleanup, Inbox suggestions and rules must skip protected folders. A rule preview says how many files were skipped and why.
- If I move a protected file myself, show a clear warning first, then allow it.
- Cleanup and Inbox suggestions wait for the chosen number of days. My own rules and actions still work on new files.

### 2.4 Learn from undo
- When I undo a suggested move, call `recordUndoneSuggestedMove`, and never suggest that move for that file again.
- Add **Reset Suggestions** to Settings.

**Checklist**
- [ ] Screenshot of "Why?" for a duplicate, an installer and a screenshot, in dark and light
- [ ] Test: a protected folder is skipped by Cleanup, by Inbox and by a rule
- [ ] Test: a new file is skipped until the wait is over
- [ ] Test: move from a suggestion, undo it, and it is not suggested again
- [ ] Protected folders and the wait survive a restart

---

## Phase 3: connect Collections, the shelf and suggested rules

The stores are in `Engine/Search/CollectionsAndShelf.swift`. Today only the phone server reads the list of collections. Nothing in the Mac app does.

### 3.1 Collections
File: `LibraryBrowserView` in `App/MainWindowViews.swift`.
- Add a Collections section to the Library sidebar with New, Rename, Delete and Reorder. Deleting says "Your files stay where they are."
- Add files by drag, right-click, multiple selection and the Command Bar action menu.
- Opening a collection shows its files. Missing files appear greyed out as "Not available", with Remove.
- `in:"Tax 2026"` searches a collection with that name, through `UnifiedSearch`. If a folder has the same name, show both choices.
- Call the existing Smart Spaces **Smart Collections**, and keep every custom one I already have. Add **Save as Smart Collection** for the current search.
- Add an endpoint that lists one collection's files, so phones can open it. It needs a paired phone and is read-only.

### 3.2 File shelf
- **Add to Shelf** in the Command Bar action menu and right-click menu, by drag, and with a shortcut that is not already used.
- Show "3 on shelf" in the Command Bar footer and the main window, only when it is not empty. Opening it lists the files, with Remove and Clear.
- Actions: Move, Rename, Zip, Merge PDFs, Add to Collection, Share. File changes open the existing Do editor with these files, then preview, run and undo as usual.
- It survives closing the bar and restarting. After a successful action, clear it and offer **Keep on Shelf**.

### 3.3 Suggested rules
- Feed `RuleSuggestionEngine` with real moves from the action history. Mark undone moves and sensitive files correctly.
- Show one card in Inbox: "You moved 3 invoices to Finance. Do this for new ones?" with **Review Rule**, **Not Now** and **Don't Suggest Again**.
- Review Rule opens the existing rule editor with a live preview. Nothing becomes a rule without my approval.
- One suggestion at a time and at most one new one a day. Never for IDs, recovery codes or protected folders.

**Checklist**
- [ ] Screenshots of the sidebar, an open collection, a missing file, the shelf and the suggestion card
- [ ] Test: a collection survives rename, move and restart
- [ ] Test: old custom Smart Spaces are still there after updating
- [ ] Test: a shelf move can be undone
- [ ] Test: three real moves lead to a suggestion; undone, dismissed and sensitive ones do not

---

## Phase 4: finish the Mac setup and Coming Up

### 4.1 First-time setup
Files: `AppUI/FirstRun.swift` and `FirstRunContainer` in `App/HistoryAndUndo.swift`. It still says "Will check access" and never checks.

1. **Folders:** choose Downloads, Desktop, Documents or another folder. Do not read them yet.
2. **Access:** after Continue, check them one at a time and show real file counts. For a denied folder: Open System Settings, Try Again, Skip.
3. **Privacy and shortcut:** let me press the shortcut and see that it works.
4. **Phone:** reuse `PhonePairingView`. "Not Now" is just as easy to choose.
5. **Try it:** live progress and a working search field, with example searches from files already found.

Quitting halfway resumes at the same step. One failing folder must not lose the others. Do not open setup for people who already finished it.

### 4.2 Coming Up
- Clicking a date opens the document at that page, with the sentence highlighted. Today Open only opens the file.
- Add **Remind Me Later**: tomorrow, next week, or one week before the date. It hides the item until then.
- The Command Bar answers "what expires soon" and "bills due this month" from the same dates.
- Notifications are off by default. They never show a document name unless I allow it.

### 4.3 Help
- Add **Run Setup Again** and **Copy Diagnostics** to Settings and the Help menu. Diagnostics contain no file names, paths, searches, addresses or device names.

**Checklist**
- [ ] Screenshots of all five setup steps, plus a denied folder and a skipped folder
- [ ] Test: quit at each step and resume
- [ ] Coming Up opens the correct page
- [ ] Test: diagnostics contain none of the private items above

---

## Phase 5: iPhone screens

Only the pairing screens are new. Search, Ask and Vault in `DowseMobileApp.swift` are still the old ones. Put each screen in its own file. Use `MobileTheme` everywhere, including `friendlyLocation`.

The goal is a calm, native iPhone app: system navigation, lists, sheets and SF Symbols. No gradients, decorative cards or coloured text squares. One primary button per screen.

**Search**
- Before typing: Coming Up (at most three, only if there are any), then Recent. Remove "On-the-Go", counts and milliseconds.
- Rows: thumbnail or type icon, file name on up to two lines, matched text with the match in gold, then location and date. Show "Page 4" and "In iCloud" only when useful. Show "Documents > Finance", never `~/username`.
- Filters below the field: All, PDFs, Documents, Images, Code.
- Loading, no results and can't connect are three different states. Today `try?` hides failures. Keep old results until new ones arrive.
- Opening a file shows progress and can be cancelled. PDFs open at the matched page. Offer Share, Save to Files and Save to Vault.
- Collections can be opened from Search, read-only.

**Ask**
- The question field is at the bottom, above the keyboard. Show three example questions before the first one.
- The answer comes first. Citations are small gold numbers. Each source shows the file, page and quoted passage, and opens at that page.
- If nothing is found, say so and show the closest files.
- On an error, show it and keep my question. Keep this session's questions, with Clear.

**Vault**
- Locked: one icon, one sentence and Unlock. Use the real method: Face ID, Touch ID or passcode.
- Let me choose which files to save before the first sync. Never copy all sensitive files automatically.
- Group by ID, Bank, Travel and Recovery. Show "Saved on this iPhone" and the date. Remove "Offline Files (0 ms)".
- Show progress per file. Separate "In iCloud on your Mac" from "Couldn't save".
- Hide the content in the app switcher. The camera, Face ID and share sheets must not cause repeated locking.

**Everywhere:** readable gold text in light mode, large text sizes, VoiceOver, Reduce Motion, 44 pt touch targets, small iPhones and iPad.

**Checklist**
- [ ] Run in Simulator against a real test server: pair by code, search, open a file, Ask, Vault, disconnect
- [ ] Screenshots of every screen on a small and a large iPhone, in dark and light, plus Search and Ask at the largest text size
- [ ] Screenshots of no results, can't connect and an unanswered question

---

## Phase 6: Android screens

Pairing by code, search and opening files work in the emulator. The design is still a rough draft: purple cards and chips, the letters "S" and "?" as tab icons, an empty start screen, a large Open button on every card, and a white clock on a white background.

- Move the screens out of `MainActivity.kt` into separate files, with a `ViewModel`. Today, switching between light and dark loses my search and the current tab.
- Define every Material colour role for light and dark, so no default purple is left. Use the same gold rules as the iPhone. Do not use wallpaper colours.
- Use real icons for tabs and file types. Make the status bar icons readable in both modes. Draw edge to edge without content going under the system bars.
- **Search:** Coming Up and Recent before typing. Rows with the same content as the iPhone. Tap a row to open it; long-press for Share. No Open button on each row. Show progress and Cancel while downloading.
- **Ask:** same behaviour as the iPhone, with tappable sources.
- **Settings:** same content as the iPhone, except Vault.
- **States:** loading, no results, can't connect and unanswered, each with a clear next step.
- Support system back, predictive back, TalkBack, large text and rotation. Add an app icon and splash screen from `Docs/design/icon.svg`.
- Use Android patterns. Do not copy iPhone controls. Vault stays iPhone-only.

**Checklist**
- [ ] Run in an emulator against a real test server: pair by link, search, open a file, Ask, disconnect
- [ ] Screenshots of every screen on `Small_Phone_API_35` and `Pixel_9_API_35`, in dark and light, plus Search and Ask with large text
- [ ] Switching light/dark and rotating keep the search text, results and tab

---

## Phase 7: Share to Dowse

The Mac can already receive files through `POST /api/upload`. Neither phone sends anything yet.

- **iPhone:** add a share extension target to `Companion/iOS/project.yml` for photos, files, links and text. Reuse the useful code in `ShareExtension` and `Shared`. The current code loads a whole file into memory and takes only the first item. Copy files in parts and accept several.
- **Android:** receive one or several shared items.
- Show the destination Mac and a Send button. If the Mac cannot be reached, keep the item and send it later. Show Waiting, Sent, or Failed with Retry.
- Use one upload ID per item and reuse it when retrying, so nothing is saved twice.
- On the Mac, new items appear in Inbox as "From <phone name>". The file must be findable by its text soon after it arrives while Dowse is open.
- If signing needs steps from me, finish the code and list them exactly.
- Then remove unused iPhone demo files, such as `DowseCompanion.swift` and unused parts of `CompanionTools.swift`, in a separate commit. Move anything still needed first.

**Checklist**
- [ ] Simulator: share a photo and a PDF; both arrive on the test server
- [ ] Emulator: share one file and several files; all arrive
- [ ] Share with the server off, start it again, and the item arrives once
- [ ] A file that is too large shows a clear message

---

## Phase 8: final check

- Run all Swift tests. Make release builds of `App`, `dowse-server` and `dowse-mcp`. Generate the Xcode project from `project.yml` and build it. Build both phone apps. Run slow, independent jobs at the same time.
- Search for each of these names and confirm a screen in `App/` leads to it: `CollectionStore`, `FileShelfStore`, `RuleSuggestionEngine`, `CleanupSafety`, `SafetySettingsStore`. If one is used only in its own file or in tests, that feature is not done.
- With made-up files, go through the whole path: setup, search, Ask, move, undo, cleanup, collection, shelf, phone pairing, phone search and share.
- Look at every screenshot. Fix cut-off text, weak contrast, uneven spacing, blank areas, wrong plurals and technical words.
- Update `AGENTS.md`, `README.md`, `Companion/README.md` and `Docs/DESIGN.md` to match what really works. Correct the false "Done" rows in `Docs/ROUND_2_REPORT.md`.
- Add both phone builds to `.github/workflows/ci.yml`, without signing.

## Report

Write `Docs/ROUND_3_REPORT.md` and give me the same content:

1. A table with every checklist item: Done, Partly done or Not done; how I reach it in the app; the commit; and the test or screenshot that proves it.
2. Exact test and build results.
3. What you could not test, with short steps for me to try on a real iPhone and Android phone.
4. The exact commands to install the Mac app and both phone apps.
5. Any decision you need from me.

Put unfinished items at the top of your final message, not at the bottom.
