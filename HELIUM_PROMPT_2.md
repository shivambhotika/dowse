# Dowse round 2: fixes, new features and better phone apps

You are continuing **Dowse** in `~/Developer/local-mac-brain`. Never edit the copy on the Desktop. Build on the existing code. Do not start over.

Work through every phase in order without waiting for me. Commit after each phase. If you run low on context, stop at the end of a phase and say which one is next.

## How "done" works this time

The last round was committed as eight finished phases, but parts were missing. For example, the "Android" commit changed only the manifest. This time:

- Every phase ends with a checklist. Do not write a commit that says a phase is finished while an item is open.
- A manifest entry, a label or a database table is not a feature. A feature is done when someone can use it from the screen.
- For every screen you add or change, run the app, take a screenshot in dark and light, look at it, and fix what is wrong. Save the final ones in `Docs/design/round-2/`, using made-up sample files only.
- If something cannot be done, leave it unticked and explain why in the report.

## Rules

1. `UnifiedSearch` is the only search engine.
2. Moves, renames and Trash go through `ChoreExecutor` / `ActionLedger`: preview first, Trash only, with undo.
3. `App/`, `Engine/`, `Models/` and `Actions/` must not use `Network`, `URLSession`, sockets, `Data(contentsOf:)` or `String(contentsOf:)`. Do not weaken the audit tests.
4. Write an explicit `AND` between FTS5 groups. Never use `NLEmbedding.sentenceEmbedding`. Keep `busyMode = .timeout(10.0)`.
5. No cloud, accounts, telemetry or paid services.
6. Database changes are new migrations after `schema-v7-dated-facts`. Never edit an old one.
7. My installed Dowse may be running on port 7842. Do not stop it, replace it or write to `~/Library/Application Support/Dowse`. Test with another port, a temporary database and `--support-dir`.
8. Never print the contents of my documents, tokens or keys.
9. Keep slow work off the main thread.
10. New files and targets must build with both `Package.swift` and `project.yml`.
11. Do not push, open a PR or merge.

**Not in this round:** approving a group of AI agent changes together. Do not build it.

**Look and wording:** use `DesignSystem` on the Mac. Gold is only for matches, citations, active filters, modes and undoable primary actions. Green is positive, amber is a suggestion or conflict, red is destructive. Write short, plain sentences. Never show words such as token, TLS, pinned, latency, host or index to the user, except under "Advanced".

---

## Phase 0: start safely

- Read `AGENTS.md`, `Docs/DESIGN.md` and this file. Trust the code when they disagree.
- You should be on `finish-remaining` with only the `HELIUM_PROMPT*.md` files untracked. If there are other changes, stop and tell me.
- Run all tests. The expected starting point is 188 passing. Then create the branch `round-2` and commit the prompt files.

---

## Phase 1: fix what is broken on the Mac and server

### 1.1 AI agent approvals
`MCPSettingsTab.approve` in `App/SettingsViews.swift` uses `try?`, then always says "Approved" and deletes the proposal.
- Remove the proposal only after the action succeeds.
- On failure, keep it and show the reason, such as "That file has moved" or "A file with this name already exists".
- Disable the button while it runs. Keep the current one-by-one approval.

### 1.2 Date finding never gets past the newest files
`DatedFactStore.refresh` picks files that have no saved dates. Most files have no dates, so it picks the same newest files on every run and never reaches older ones. It also runs only at launch, with a limit of 200.
- Record every scanned file with its modified date, even when nothing was found.
- Continue in small batches until all files are scanned, then run after indexing new or changed files.
- Do not hold one database write open for a whole batch. Pause when indexing is paused.
- `upcoming()` sorts oldest first before applying its limit, so very old dates can hide upcoming ones. Return Overdue (last 90 days), Next 30 days and Later separately.
- Test with 1,000 files where only the oldest one has an expiry date.

### 1.3 Pairing by code
Typing the code on the iPhone cannot work: without a fingerprint, `PinnedTLSDelegate` falls back to normal checks, which reject the Mac's self-signed certificate.
- For manual pairing, first open a connection that only reads the certificate fingerprint and sends no code.
- Show the first 16 characters in groups of four: "Does this match your Mac?"
- Send the code only after I tap "Yes, It Matches", using that exact fingerprint. The Mac already shows its fingerprint under "Can't scan?"; use the same format in both places.
- Never accept an unchecked certificate or fall back to HTTP.

**Checklist**
- [ ] A failed agent move keeps the proposal and shows why
- [ ] The 1,000-file date test passes
- [ ] The real server pairs by QR secret and by code in an automated test

---

## Phase 2: iPhone app

The app is `Companion/iOS/DowseMobile/`. Split `DowseMobileApp.swift` into one file per screen. The QR scanner to reuse is in `Companion/iOS/CompanionTools.swift`.

### 2.1 Look and structure

Aim for a calm, native iPhone app: system navigation, lists, sheets, materials and SF Symbols. No custom tab bar, gradients or decorative cards.

- Three tabs: **Search**, **Ask**, **Vault**. Remove the Connection tab. Settings opens from a gear on Search.
- Create one `MobileTheme` file for colours, spacing and shared row, button and empty-state views. The current gold is hard to read on white, so use a darker gold for text in light mode (the phone web page already uses `#9A5B0B`). Check contrast.
- Keep one primary button per screen. Use rounded file thumbnails or type icons, not red, blue, green and purple text squares.
- Support Dynamic Type up to accessibility sizes, VoiceOver, Reduce Motion, small iPhones and iPad width. Touch targets are at least 44 pt.
- Use light haptics only for a successful scan, a save and an unlock.

### 2.2 Connecting

1. **Welcome:** app mark, "Find anything on your Mac, from your phone.", a small picture of where the QR is, primary button **Scan QR Code**, and a text button **Enter Code Instead**.
2. **Scanner inside the app:** full screen with a clear frame, torch, Cancel and Enter Code Instead. Ask for the camera only after the tap. Add `NSCameraUsageDescription` in `project.yml`. If denied, show Open Settings.
3. **Confirm:** a sheet with "Connect to <Mac name>?" Do not show the raw fingerprint when it came from the QR.
4. **Connecting:** show progress, try all addresses at the same time, and stop after 10 seconds with a useful message and Try Again.
5. **Connected:** a short success moment, then Search.

Keep the system Camera link working. For a wrong QR, say "That isn't a Dowse code" and keep scanning.

### 2.3 Search

- **Before typing:** Coming Up (at most three, only if there are any), then Recent. No "On-the-Go", counts or milliseconds.
- **Rows:** thumbnail or icon, file name on up to two lines, matched text with the match in gold, then location and date. Show the page as "Page 4". Show "In iCloud" only when needed.
- **Bug:** locations show as `~/username/Documents`. Show friendly locations such as "Documents > Finance", as the Mac does.
- Filters sit below the search field: All, PDFs, Documents, Images, Code.
- Keep the last results until new ones arrive. Show loading, no results and can't connect as different states. Right now a failed search looks like nothing happened.
- Show the connection only when there is a problem: a small banner with Retry.
- Tapping a file shows progress and can be cancelled. Open PDFs at the matched page. Offer Share and Save to Files. Long-press offers Open, Share and Save to Vault.
- Swipe down to refresh.

### 2.4 Ask

- Put the question field at the bottom, above the keyboard, like a message.
- Before asking, show three example questions based on kinds of files that exist.
- Show the answer first in readable text. Citations are small gold numbers I can tap. Each source row shows the file, page and the quoted passage, and opens at that page.
- If nothing is found, say so and show the closest files as rows I can open.
- **Bug:** connection errors currently disappear without a message. Show them and keep my question.
- Keep this session's questions so I can scroll back. Add Clear.

### 2.5 Vault

- Locked screen: one icon, one sentence and Unlock. Use the real method name: Face ID, Touch ID or passcode.
- Group files by ID, Bank, Travel and Recovery. Show "Saved on this iPhone" and the date. Remove "Offline Files (0 ms)" and technical status text.
- Let me choose which files to save before the first sync. Do not copy every sensitive file automatically.
- Show progress per file, and separate "In iCloud on your Mac" from "Couldn't save".
- Cover the app switcher preview. The app locks when inactive now; make sure the camera, Face ID and share sheets do not cause a lock loop.

### 2.6 Settings

My Mac (name, connected or last seen), How it works, Remove Saved Files, Disconnect, and Advanced for addresses and fingerprint. Disconnecting asks whether to keep saved Vault files.

**Checklist**
- [ ] Every screen above exists and was checked in Simulator: small and large iPhone, dark and light, largest text size
- [ ] Pairing by code, search, Ask, opening a file and Vault were run in Simulator against a real test server
- [ ] The scanner builds. List the real camera test as something I must do

---

## Phase 3: Android app

The Android app is still the old version. Its server client uses HTTP, but Android now blocks that and the server requires HTTPS. I also expect the current source not to compile: `CompanionTools.kt` uses ZXing, Material icons and an `Intake` type that the project does not declare. Confirm this first.

Java 17 is at `/opt/homebrew/opt/openjdk@17`, the SDK is at `~/Library/Android/sdk`, and there are emulators such as `Pixel_9_API_35` and `Small_Phone_API_35`.

- Get a clean `./gradlew :app:assembleDebug` first. Remove dead demo code in its own commit.
- **Connection:** use HTTPS pinned to the fingerprint, multiple saved addresses, separate errors and `Authorization` headers. Follow the iPhone behaviour in Phases 1.3 and 2.2. Replace `100.x.y.z` and every HTTP default.
- **Pairing:** an in-app live QR scanner that does not need Google Play services, for example CameraX with ZXing. Handle the existing `dowse://pair` intent on cold and warm start. Nothing reads it today.
- **Storage:** protect the token with an Android Keystore key. Remove the old plain token.
- **Opening files:** `ACTION_VIEW` currently sends a link containing the token to the browser. Download inside the app, show progress and open through `FileProvider`. A token must never be in a URL.
- **Structure:** Material 3 with a bottom navigation bar for Search and Ask, and Settings from the top bar. Do not copy iOS controls.
- **Design:** support light and dark, edge to edge, system back, predictive back, rotation, TalkBack and large text. Use the same gold rules, wording, row content, empty states and errors as the iPhone app.
- **Screens:** Welcome, Scanner, Enter Code, Confirm, Search with Coming Up and Recent, Ask with tappable sources, and Settings.
- Move screens and network code into separate files. Keep state in a `ViewModel` so rotation does not lose it.
- Add an app icon and splash screen from the existing Dowse mark.

The offline Vault stays iPhone-only for now.

**Checklist**
- [ ] The debug build succeeds with the exact command recorded
- [ ] Pairing by code, search, Ask and opening a file work in an emulator against a real test server
- [ ] Screens were checked on a small and a large emulator, in dark and light, with large text

---

## Phase 4: finish the Mac screens

### 4.1 First-time setup
Files: `AppUI/FirstRun.swift` and `FirstRunContainer` in `App/HistoryAndUndo.swift`. It says "Will check access" but never checks.

1. **Folders:** choose Downloads, Desktop, Documents or another folder. Do not read them yet.
2. **Access:** after Continue, check them one at a time and show real file counts. For a denied folder: Open System Settings, Try Again, Skip.
3. **Privacy and shortcut:** let me press the shortcut and see that it works.
4. **Phone:** reuse `PhonePairingView(compactForOnboarding:)`. "Not Now" is just as easy to choose.
5. **Try it:** live progress and a working search field, with example searches from files already found.

Quitting halfway resumes at the same step. One failing folder must not lose the others. Do not reopen setup for existing users.

### 4.2 Coming Up
- Add it to the top of Inbox, only when there are dates. Use the groups from Phase 1.2.
- Each row shows the document, "Expires 14 Mar 2027" and the page. Clicking opens that page with the sentence highlighted.
- Actions: Remind Me Later, Not a Real Date, Hide This Document.
- The Command Bar answers "what expires soon" and "bills due this month" from the same data.
- Notifications are off by default and never show a document name unless I allow it.

### 4.3 Settings and phone access
- Replace the last blue buttons (`.borderedProminent`, lines 77 and 155 of `App/SettingsViews.swift`).
- Add Run Setup Again and Copy Diagnostics to Settings and the Help menu. Diagnostics contain no names, paths, searches or addresses.
- The Inbox phone card says "Open Settings > Phone to connect over encrypted local HTTPS." Change it to "Search your Mac from anywhere at home." and add a **Connect** button that opens pairing. If Tailscale is available, say "from anywhere".
- Rewrite other technical text in the pairing view in the same way.
- Look at the QR screen at the smallest Settings size. The QR is at least 220 pt, sharp, and on white with a clear margin.

**Checklist**
- [ ] A fresh test profile goes through all five setup steps, including a denied and a skipped folder
- [ ] Coming Up opens the correct page
- [ ] Each Settings tab was checked in dark and light

---

## Phase 5: safer cleanup

### 5.1 "Why?" on every cleanup item
- Each item gets a plain verdict: **Safe to remove**, **Look first** or **Keep**.
- Expanding it shows what it is, where it came from (`files.source_url`, showing only the site name), when it was added and last opened, and what happens if it goes. Example: "You can download this installer again from example.com."
- Leave out facts Dowse does not know. Never invent a source or a last-opened date.
- The verdict comes from fixed, tested rules, not AI. IDs, financial documents, recovery codes, and the only copy of a personal file are never "Safe to remove".
- Nothing is ticked in advance.

### 5.2 Real space savings
- Files that share storage must not count as space saved. Check hard links by device and inode. For APFS copies, use the file system's private-size information if it is available through a public API.
- If the real saving cannot be known, say "Up to 240 MB".
- Say "Space is freed when you empty the Trash".

### 5.3 Protected folders and new files
- Settings > Folders: **Protected folders**, with Add Folder and Remove. Also offer "Protect This Folder" on a file's action menu.
- Cleanup, Inbox suggestions and rules skip protected folders and everything inside them. A rule preview says how many files were skipped and why.
- Moving a protected file myself still works, after a clear warning.
- Dowse makes no suggestions for files added in the last 3 days. Let me choose Off, 1, 3 or 7 days. My own rules and actions still work on new files.
- If I undo a suggested move, do not suggest that move for that file again. Add Reset Suggestions in Settings.

**Checklist**
- [ ] Tests cover verdict rules, hard links, nested protected folders, symlinks, the 3-day limit and undo learning
- [ ] Duplicates, installers and screenshots all show "Why?"

---

## Phase 6: organise without mess

### 6.1 Collections
- A collection groups files without moving or copying them. One file can be in several.
- Refer to files by their Dowse file ID, so a collection survives renames and moves. Show missing or unplugged files as unavailable. Do not remove them silently.
- Put Collections in the Library sidebar with New, Rename, Delete and Reorder. Deleting one says "Your files stay where they are."
- Add files by drag, right-click, the Command Bar action menu or multiple selection.
- `in:"Tax 2026"` works in search when the name matches a collection. If a folder has the same name, show both choices instead of guessing.
- Keep existing Smart Spaces as **Smart Collections**. Let me save the current search as one. Migrate existing custom spaces without losing any.
- Phones can view collections, but not edit them in this round. Add a read-only endpoint that requires a paired phone.

### 6.2 File shelf
- A small shelf holds files while I search in different places. Add a file with a shortcut that does not conflict with current ones, a drag, or the action menu.
- The Command Bar footer and main window show "3 on shelf". Opening it lists the files, with Remove and Clear.
- Actions: Move, Rename, Zip, Merge PDFs, Add to Collection, Share. File changes open the existing Do editor with these files filled in, then preview, run and undo as usual.
- The shelf survives closing the bar and restarting. It never moves or copies files by itself. Clear it only after a successful action, and offer to keep it.

### 6.3 Suggested rules
- After I move at least three similar files to the same folder through Dowse within 30 days, offer one rule in Inbox. Example: "You moved 3 invoices to Finance. Do this for new ones?"
- "Similar" means the same document type or a clear shared word in the name, plus the same file type. Show why it was suggested. Undone moves do not count.
- Buttons: Review Rule, Not Now, Don't Suggest Again. Review opens the existing rule editor with a live preview. Nothing becomes a rule without my approval.
- At most one suggestion at a time and one new suggestion a day.
- Never suggest rules for IDs, recovery codes or protected folders.

**Checklist**
- [ ] Collections survive rename, move and restart, and old Smart Spaces were migrated
- [ ] Shelf actions can be undone
- [ ] Tests cover rule suggestions, undone moves, dismissals and sensitive files

---

## Phase 7: Share to Dowse

- iPhone: a share extension for photos, files, links and text. Reuse the useful code in `Companion/iOS/ShareExtension` and `Shared`.
- Android: receive single and multiple shared items.
- Show the destination and a Send button. If the Mac is unreachable, keep the item and send it later. Show Waiting, Sent, or Failed with Retry.
- Server: add an authenticated upload endpoint. Write large files to disk in parts, limit each to 100 MB, clean the name, never overwrite, and move the finished file into `~/Documents/Dowse Inbox/`. A repeated upload ID must not create a second file.
- `/api/capture` and uploads use the normal indexing pipeline and create one index entry each.
- On the Mac, new items appear in Inbox as "From <phone name>".
- If the iPhone extension needs signing changes I must make, finish the code and list the exact steps.

After this, remove the unused iPhone demo files in a separate commit.

**Checklist**
- [ ] A file sent twice, a full-size file, a too-large file and an interrupted upload were tested
- [ ] Sharing was tested in Simulator and in an emulator

---

## Phase 8: final check

- Run all Swift tests. Make release builds of `App`, `dowse-server` and `dowse-mcp`. Build both phone apps. Run slow, independent jobs at the same time.
- Use generated files to test the full path: setup, search, Ask, move, undo, cleanup, collection, shelf, phone pairing, phone search and share.
- Go through every screenshot once more. Look for cut-off text, weak contrast, uneven spacing, blank areas, wrong plurals and technical words.
- Update `AGENTS.md`, `README.md`, `Companion/README.md` and `Docs/DESIGN.md` to match what really works.
- Add both phone builds to CI, without signing.

## Report

Write `Docs/ROUND_2_REPORT.md` and give me the same content:

1. A table with every checklist item: Done, Partly done or Not done; the commit; and the test or screenshot that proves it.
2. Exact test and build results.
3. Everything you could not test, with short steps for me to try on a real iPhone and Android phone.
4. The exact commands to install the new Mac app and the phone apps. Do not install them over my current versions yourself.
5. Any decision you need from me.
