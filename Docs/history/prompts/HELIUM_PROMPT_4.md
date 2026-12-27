# Dowse round 4: make it really work

You are continuing **Dowse** in `~/Developer/local-mac-brain`, on the branch `round-2`. Never edit the copy on the Desktop. Build on the existing code. Do not start over or add features that are not listed here.

## How this round works

This file has five parts. **Do only the part I name in my message, then stop and report.** I will have it checked before you start the next one. Do not begin the next part, even if there is time.

In round 3, some items were marked Done because the code was mentioned in `App/`. But the suggested rules card could never appear, and clicking a collection still showed all files. So the proof is different now.

For every item:

1. **Write down what happens now.** Use the feature, or write a test that fails.
2. **Fix it.**
3. **Use it again** the way I would, from the normal start screen, and check the result, not only that the button exists.
4. **Give proof:** the test name, or before and after screenshots. For a button, the "after" picture must show what happened *after* pressing it.

These are not proof: "it builds", "it is referenced in `App/`", or a picture of the button.

If you cannot use a feature yourself, mark it **Not checked** and say why. An item with one missing point is **Partly done**.

When the logic is inside a SwiftUI view, move the decision into a small function in `Engine/` and test that function. The view must call the same function.

## Rules

1. `UnifiedSearch` is the only search engine.
2. Moves, renames and Trash go through `ChoreExecutor` / `ActionLedger`: preview first, Trash only, with undo.
3. `App/`, `Engine/`, `Models/` and `Actions/` must not use `Network`, `URLSession`, sockets, `Data(contentsOf:)` or `String(contentsOf:)`. Do not weaken the audit tests.
4. Write an explicit `AND` between FTS5 groups. Never use `NLEmbedding.sentenceEmbedding`. Keep `busyMode = .timeout(10.0)`.
5. No cloud, accounts, telemetry or paid services.
6. Database changes are new migrations after `schema-v9-collections-shelf`. Never edit an old one.
7. My installed Dowse may be running on port 7842. Do not stop it, replace it, or write to `~/Library/Application Support/Dowse`. Test with another port and temporary `--db`, `--support-dir` and `--inbox-dir` folders.
8. Never print the contents of my documents, tokens or keys. Tests and screenshots use made-up files only.
9. Keep slow work off the main thread. Do not read the database inside a list row or a view `body`; load it once and keep it in state.
10. New files must build with both `Package.swift` and `project.yml`.
11. Do not push, open a PR, merge or install anything over my current apps.
12. Do not build group approval of AI agent changes.

**Look and wording:** gold is only for matches, citations, active filters, modes and undoable primary actions. Green is positive, amber is a suggestion or conflict, red is destructive. Use short, plain sentences. Never show words such as token, TLS, pinned, latency, host, URL or index, except under "Advanced".

---

# Part 1: Mac features that look finished but do nothing

### 1.0 Before you start
- Run `git status`. The only expected change is `HELIUM_PROMPT_4.md`. Commit it. If there is anything else, stop and tell me.
- Run all Swift tests. There are 196. One failed once while other builds were running, then all passed. Run the suite three times, once while a build is running. If a test fails, name it and fix the cause. Do not just give it more time or remove it.
- `DowseAppState(storageRoot:)` already exists. Add a Debug-only launch option that starts the normal app with a temporary storage folder, so you can click through it without touching my data. Release builds must ignore it.

### 1.1 Opening a collection shows the wrong files
In `LibraryBrowserView` (`App/MainWindowViews.swift`), clicking a collection sets `selectedCollectionID` and calls `reload()`. But `reload()` never looks at it, so the normal file list appears.
- Show only that collection's files. Searching while it is open searches inside it, through `UnifiedSearch`.
- Switching from a collection to the Smart Space that was selected before must also reload.
- Missing files are greyed out as "Not available", with Remove.
- Add Rename, Reorder and Remove from Collection. Delete asks first and says "Your files stay where they are."
- **Test:** two collections with different files show the right files, including after a rename, a move and a restart.

### 1.2 The suggested rule card never appears
`InboxView` has a `suggestedRule` that is never given a value. `RuleSuggestionEngine.suggest(from:)` is only called by tests.
- Build its list from the real move history in the database. Include whether each move was undone and whether the file is sensitive. Load it when Inbox opens and after a move or undo.
- Today it groups only by file type and folder, so three unrelated PDFs suggest moving *every* PDF. Group by document type or a clear shared word in the name, plus the file type. Use wording such as "You moved 3 invoices to Finance. Do this for new ones?"
- Add **Review Rule**. It opens Rules with the draft filled in and a live preview. Nothing is saved until I press Save Rule.
- **Not Now** hides it for a day, also after a restart. **Don't Suggest Again** is permanent. Show at most one new suggestion a day.
- **Test with real moves through `ChoreExecutor`:** three invoices give a suggestion. Two invoices, unrelated PDFs, undone moves, IDs and protected folders do not.

### 1.3 Protected folders do not protect
Cleanup only shows a "Keep" label, and I can still tick the file. Inbox and rules ignore protected folders completely.
- Leave protected files out of every Cleanup list, total and count, including duplicates. A protected copy may be the one that is kept, but never the one that is removed.
- Leave them out of Inbox suggestions, in SQL or before the limit, so they do not use up the list.
- Skip them in rules. The preview says "2 files skipped because they are in a protected folder."
- Check again just before the action runs, in case the setting changed.
- Files with the verdict **Keep** cannot be ticked one by one or with Select All.
- If I move a protected file myself, show a warning first, then allow it.
- Add **Protect This Folder** to the file action menu.
- **Test:** the same protected file is left out of Cleanup, Inbox and a rule. Include a subfolder and a symlink.

### 1.4 The wait for new files is saved but not used
Nothing calls `isWithinCooldown`.
- Use it in Cleanup and Inbox suggestions. Base it on when the file was added, not when it was last changed. If there is no reliable added date, say what you used instead.
- My own rules and actions still work on new files.
- **Test:** Off, 1, 3 and 7 days.

### 1.5 Undoing a suggested move teaches nothing
Nothing calls `recordUndoneSuggestedMove` or reads `undoneSuggestedMoves`.
- Remember which moves came from an Inbox suggestion. When one is undone, from any place in the app, save it.
- Do not suggest moving that file to that folder again.
- Reset Suggestions clears this list, skipped files and dismissed rules. Ask first.
- **Test:** suggest, move, undo, look again; then reset and look again.

### 1.6 Run Setup Again does nothing
`SettingsViews.swift` sets the app preference `dowse.firstRunCompleted`, but the app checks the database setting `hasCompletedFirstRun`.
- Use one setting only. Run Setup Again opens setup right away, without a restart, from step 1. Existing folders and settings stay.
- Add Run Setup Again and Copy Diagnostics to the Help menu too.

### 1.7 "Why?" is missing for duplicates and does not know enough
- Add the verdict and **Why?** to each duplicate copy. The kept copy says why it is kept. It must change when I press "Keep this".
- Use the saved document category as well as the file name. An ID called `scan_004.pdf` must never be "Safe to remove".
- Pass the real `source_url` and show only the site name. Show when the file was added and what happens if it goes. Leave out what Dowse does not know.
- For an installer, say "This app is already installed" only when Dowse found that app.
- Use `reclaimableBytes` for the totals. Say "Up to" only when the real number is not known.

### 1.8 The file shelf shows ID codes and cannot do anything
- Show icons, file names and locations. Missing files say "Not available".
- Add actions: Move, Rename, Zip, Merge PDFs, Add to Collection, Share. File changes open the existing Do editor with these files filled in, then preview, run and undo as usual. Disable an action that does not fit, such as Merge PDFs with no PDFs.
- **Add to Shelf** also works from the Command Bar action menu, right-click, multiple selection and drag, not only from the small plus button in Library.
- Show "3 on shelf" in the Command Bar footer and the main window.
- After a successful action, clear it and offer **Keep on Shelf**.

**Part 1 is finished when** each item has a test that failed before and passes now, plus screenshots after pressing the button, in dark and light: an open collection, a missing file, the rule card, the filled-in rule, "Why?" for a duplicate, an installer and a screenshot, a rule preview with skipped files, and the shelf with files.

---

# Part 2: Mac setup and Coming Up

### 2.1 First-time setup
Files: `AppUI/FirstRun.swift` and `FirstRunContainer` in `App/HistoryAndUndo.swift`. It still says "Will check access" and never checks.

1. **Folders:** choose Downloads, Desktop, Documents or another folder. Do not read them yet.
2. **Access:** after Continue, check them one at a time and show real file counts. For a denied folder: Open System Settings, Try Again, Skip.
3. **Privacy and shortcut:** let me press the shortcut and see that it works.
4. **Phone:** reuse `PhonePairingView`. "Not Now" is just as easy to choose.
5. **Try it:** live progress and a working search field, with example searches from files already found.

Quitting halfway resumes at the same step. One failing folder must not lose the others. Do not open setup for people who already finished it.

### 2.2 Coming Up
- Clicking a date opens the document in Dowse at the right page, with the sentence highlighted. Today Open only opens the file.
- Add **Remind Me Later**: tomorrow, next week, or one week before the date. It hides the item until then.
- Find dates soon after new or changed files are read, not only at launch.
- The Command Bar answers "what expires soon" and "bills due this month" from the same dates.
- Notifications are off by default and never show a document name unless I allow it.

### 2.3 Phone screen on the Mac
- Connect in Inbox opens the pairing sheet. Check that the QR is fully visible, at least 220 pt and on white. Close the sheet early and check that pairing stops. Finish pairing and check that it closes.

**Part 2 is finished when** there are screenshots of all five setup steps, a denied folder, a skipped folder, the Inbox pairing sheet, and a date opened at the right page, in dark and light. Tests cover quitting and resuming at each step, one failing folder, and Remind Me Later.

---

# Part 3: iPhone

Connecting by link, the Settings gear and Disconnect were checked and work. Do not rebuild them. Search, Ask, Vault and Settings are still the old design.

What is wrong in light mode now:
- File names are bright yellow, and the size and location below them are almost invisible. This comes from `.tint(oreGold)` on the list buttons in `DowseMobileApp.swift`.
- The screen says "On-the-Go & Recent", "4 recent" and shows a permanent "Connected" row.
- Settings is called "Connection" and shows "Host" and "URL".
- Connecting from the Camera app still shows "Fingerprint: …", and nothing shows that it is working for the first seconds.

Put each screen in its own file and use `MobileTheme` everywhere. Aim for a calm, native iPhone app: system navigation, lists, sheets and SF Symbols. No gradients, decorative cards or coloured text squares.

**Connecting:** ask only "Connect to <Mac name>?". Show "Connecting…" straight away. Try all addresses at the same time and stop after 10 seconds with a useful message and Try Again. Add a torch button to the scanner. For a wrong code, say "That isn't a Dowse code" and keep scanning.

**Search**
- Before typing: Coming Up (at most three, only if there are any), then Recent.
- Rows: thumbnail or type icon, file name in the normal text colour on up to two lines, matched text with the match in gold, then location and date in readable grey. Show "Page 4" and "In iCloud" only when useful.
- Filters below the field: All, PDFs, Documents, Images, Code.
- Show the connection only when there is a problem, as a small banner with Retry.
- Loading, no results and can't connect are three different states. Today `try?` hides failures.
- Opening a file shows progress and can be cancelled. PDFs open at the matched page. Offer Share, Save to Files and Save to Vault.
- Collections can be opened from Search, read-only, using `/api/collections` and `/api/collections/items`.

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

**Settings:** My Mac (name, connected or last seen), How It Works, Remove Saved Files, Disconnect, and Advanced (addresses, fingerprint). Add Done. Disconnect asks whether to keep saved Vault files.

**Everywhere:** text contrast of at least 4.5 to 1, large text sizes, VoiceOver, Reduce Motion, 44 pt touch targets, small iPhones and iPad.

**How to test:** use a temporary `dowse-server`. The iPhone app accepts only home network and Tailscale addresses, so use this Mac's Wi-Fi address, not `127.0.0.1`. The server only queues new files for reading. For Ask and Coming Up, prepare a temporary database whose made-up files have already been read.

Another session uses the simulator `iPhone 16 Pro Max`. Leave it alone and use a different one. Do not use my real iPhone.

**Part 3 is finished when** you have paired, searched, opened a file, asked a question with an answer, asked one without, used Vault and disconnected in Simulator. Save screenshots of every screen on a small and a large iPhone, in dark and light. Add Search and Ask at the largest text size, and the no results and can't connect states.

---

# Part 4: Android

Connecting by link, search and opening files were checked and work. Do not rebuild them. There is still no QR scanner, and the design is a rough draft: purple cards and chips, the letters "S" and "?" as tab icons, an empty start screen, an Open button on every card, and a white clock on a white background.

- **QR scanner:** in the app, without Google Play services, for example CameraX with ZXing. Ask for the camera when I tap Scan. Handle denied access, wrong codes, torch and Enter Code Instead. Use the existing `pairWithSecret`.
- **Welcome:** Scan QR Code is the main button. Typing the address and code moves behind Enter Code Instead.
- **Errors:** a failed connection currently shows "Failed to connect to /10.0.2.2:18942". Say "Can't reach your Mac. Make sure both devices are on the same Wi-Fi." with Try Again. Stop trying other addresses when the Mac says the code is wrong or has expired.
- **Structure:** move the screens out of `MainActivity.kt` into separate files, with a `ViewModel`. Changing between light and dark, or rotating, must keep the search, results and tab.
- **Colours:** define every Material colour role for light and dark, so no default purple is left. Use the same gold rules as the iPhone. Do not use wallpaper colours.
- **Icons and edges:** real icons for tabs, settings and file types. Status bar icons are readable in both modes. Content does not go under the system bars. Add an app icon and splash screen from `Docs/design/icon.svg`.
- **Search:** Coming Up and Recent before typing. Rows with the same content as the iPhone. Tap a row to open it; long-press for Share. Remove the Open buttons. Show progress and Cancel while downloading.
- **Ask:** same behaviour as the iPhone, with tappable sources.
- **Settings:** same content as the iPhone, except Vault.
- **States:** loading, no results, can't connect and unanswered, each with a clear next step.
- Support system back, predictive back, TalkBack, large text and rotation. Use Android patterns. Do not copy iPhone controls.

**How to test:** the emulator reaches this Mac at `10.0.2.2`. Wait until it has a network after starting. Use `Small_Phone_API_35` and `Pixel_9_API_35` with `-read-only`.

**Part 4 is finished when** you have paired by link and by code, searched, opened a file, asked a question, rotated, changed between light and dark, and disconnected in an emulator. Save screenshots of every screen on both emulators, in dark and light, plus Search and Ask with large text. The real camera scan may stay as a step for me.

---

# Part 5: Share to Dowse and final check

### 5.1 Share to Dowse
The Mac can already receive files through `POST /api/upload`. Neither phone sends anything yet.
- **iPhone:** add a share extension target to `Companion/iOS/project.yml` for photos, files, links and text. Reuse the useful code in `ShareExtension` and `Shared`. The current code loads a whole file into memory and takes only the first item. Copy files in parts and accept several.
- **Android:** receive one or several shared items.
- Show the destination Mac and a Send button. If the Mac cannot be reached, keep the item and send it later. Show Waiting, Sent, or Failed with Retry.
- Use one upload ID per item and reuse it when retrying, so nothing is saved twice.
- On the Mac, new items appear in Inbox as "From <phone name>" and can be found by their text soon after, while Dowse is open.
- If signing needs steps from me, finish the code and list them exactly.
- Then remove unused iPhone demo files, such as `DowseCompanion.swift` and unused parts of `CompanionTools.swift`, in a separate commit. Move anything still needed first.

**Test:** share a photo, a PDF and several files; share with the server off, then start it and check that each item arrives once; share a file that is too large.

### 5.2 Final check
- Run all Swift tests. Make release builds of `App`, `dowse-server` and `dowse-mcp`. Generate the Xcode project from `project.yml` and build it. Build both phone apps.
- With made-up files, go through the whole path: setup, search, Ask, move, undo, cleanup, collection, shelf, suggested rule, phone pairing, phone search and share.
- Look at every screenshot. Fix cut-off text, weak contrast, uneven spacing, blank areas, wrong plurals and technical words.
- Update `AGENTS.md`, `README.md`, `Companion/README.md` and `Docs/DESIGN.md` to match what really works. Correct the wrong "Done" rows in the round 2 and round 3 reports.
- Add both phone builds to `.github/workflows/ci.yml`, without signing.

---

## Report after each part

Commit, then add a section to `Docs/ROUND_4_REPORT.md` and give me the same content:

1. **Not finished or not checked**, first.
2. A table with one row for **every bullet** in that part: Done, Partly done, Not done or Not checked; what you pressed; what happened; and the test or screenshot. Do not combine several bullets into one row.
3. Exact test and build results, including any test that failed even once.
4. Steps only I can do, written simply.

Save screenshots in `Docs/design/round-4/part-1/` and so on. Then stop.
