# Dowse version one: build the rest and close it

You are finishing **Dowse**: a Mac app, its companion server, an iPhone app and an Android app. They work today. This prompt is the last large one. It replaces every earlier prompt.

When it is done, version one has:

1. One look on every screen: glass bars and panels, glass folders, black and gold.
2. Search filters: type, date and folder, on Mac, iPhone and Android.
3. Share to Dowse from iPhone and Android.
4. Better names for messy files, taken from what is written inside them.
5. A fast start, and almost no work when idle.
6. Small, careful movement and feedback everywhere.
7. All known bugs closed, every screen looked at, and a release build ready to sign.

**Not in version one. Do not build:** family sharing, finding people or scenes in photos, "forgotten downloads", accounts, cloud, usage tracking.

Work through Parts 0 to 12 in order. Commit after each part and continue without waiting for me. Stop only for a reason named in "When to stop".

---

## Where things are

| What | Where |
|---|---|
| **The code you change** | `~/Developer/local-mac-brain-new-look` |
| Artwork, icons, ready-made code | `~/Developer/local-mac-brain-icons`, branch `app-icons`, not committed yet |
| Pictures of the screens | `Docs/design/v1/screens/`, each in `dark-` and `light-` |
| All in-app pictures on one sheet | `Docs/design/v1/pictures.png` |
| Ready-made code | `Docs/design/v1/code/` |

The pictures are the target. Everything in them is made up. Where a picture and this text disagree, follow the text and say so in the report.

**Never touch:** `~/Desktop/local-mac-brain`, `~/Developer/local-mac-brain`, `local-mac-brain-dowse-ui`, the installed Dowse app, port 7842, `~/Library/Application Support/Dowse`, my real iPhone, and the simulators "iPhone 17-b1" and "iPhone 16 Pro Max".

## Rules for every part

1. `UnifiedSearch` is the only search engine. No screen filters or ranks by itself.
2. Every move, rename and Trash goes through `ChoreExecutor` and `ActionLedger`: preview, then do, then undo. Never delete a file for good.
3. `App/`, `Engine/`, `Models/` and `Actions/` must not use `Network`, `URLSession`, sockets, `Data(contentsOf:)` or `String(contentsOf:)`. The audit test must pass unchanged.
4. Always write `AND` between FTS5 groups. Never use `NLEmbedding.sentenceEmbedding`. Keep `busyMode = .timeout(10.0)`.
5. Database changes are new migrations after `schema-v11-dated-fact-snoozes`. Never edit an old one.
6. Never weaken, skip or delete a test to make it pass.
7. Never print or copy the contents of my personal documents, tokens or keys. Never print the contents of the files named in rule 6 of `AGENTS.md`. Test only with made-up files in a temporary folder, a temporary support folder and another port.
8. In the test app, never confirm a move: its folders point at my real `~/Documents`.
9. Nothing is ticked, moved, renamed or removed until I choose it.
10. Every answer and every date shows the sentence it came from.
11. New files must build with both `Package.swift` and `project.yml`.
12. Use plain words on screen. No technical words such as index, chunk, semantic, token, OCR, Ledger or MCP, except in Settings > Agents and Advanced.

## When to stop

- Less than 3 GB is free on the disk. Say so. Do not delete anything you did not create.
- A test that passed before now fails and you cannot find why.
- Something needs my Apple account, a password or a real phone. Finish everything else, then list it.

---

# Part 0: set up

1. Check free space. A full check of all three apps needs about 8 GB.
2. In `local-mac-brain-icons`, look at `git status`, then commit everything on `app-icons`: `App icons, in-app pictures and design reference`. That copy holds only some folders, so use `git add --sparse -A`. `Companion/Android/app/src/main/res/drawable/dowse_mark.png` is meant to be deleted: vector files replace it.
3. In `local-mac-brain-new-look`, create the branch `v1` from `new-look`. Cherry-pick the `app-icons` commit. Resolve conflicts by keeping newer code and the new artwork.
4. Build all three apps and run all tests once, before you change anything. Write down the numbers. The Swift tests have not run since the last changes, so fix real failures first.
5. Read Apple's own guides, already on this Mac, before you use glass:
   `/Applications/Xcode.app/Contents/PlugIns/IDEIntelligenceChat.framework/Versions/A/Resources/AdditionalDocumentation/SwiftUI-Implementing-Liquid-Glass-Design.md` and the `AppKit-` one beside it.

**Check:** the new icon shows in the Dock, the menu bar, the iPhone Home Screen and the Android launcher (round, square and themed). The Mac release build is made by copying a program file into an app folder, so confirm that `Assets.car` is inside `Dowse.app/Contents/Resources` and that `NSImage(named: "ArtWelcome")` and `NSImage(named: "MenuBarGlyph")` are not nil in the finished app.

---

# Part 1: speed

Do this first, because everything else is tested on top of it.

### What is wrong now

- On 21,021 made-up files, the first search after a start took 16 to 26 seconds. Later ones took 10 to 125 ms.
- The cause: `EntityIndexer.backfillFromChunks(limit: 4_000)` in `Engine/Search/SemanticConcepts.swift` rewrites the details of the newest 4,000 files in **one** write, at **every** start, even when nothing changed. `BrainDatabase` uses one `DatabaseQueue`, so every search waits for it.
- It is called from `DowseServer/CompanionServer.swift` (about line 102) and `App/DowseAppState.swift` (about line 185), next to `DatedFactStore.refreshAll`, `backfillMissing(25_000)`, `refreshICloudCache(25_000)` and `backfillAddedAt`.
- When idle, `IndexingCoordinator.start()` looks for work every second, and `DowseAppState` publishes and counts every file on the main thread every second.

### What to build

1. Save, for each file, which version of the detail rules has read it. Only read files that are new, changed or read by an older version.
2. Do background work in batches of 100 files or fewer. Let waiting searches run between batches.
3. Let reads continue during a write. Prefer GRDB's `DatabasePool` (the database already uses WAL). If `sqlite-vec` or the tests prevent that, keep the queue with small batches and explain why.
4. Only one process does the start-up work. Use a short lease row in the database, so the app and `dowse-server` do not both do it.
5. Wake the indexer with a signal when there is work. Keep a slow check every 60 seconds as a safety net.
6. Publish state only when a value has changed. Count files off the main thread, at most once every 2 seconds while indexing.
7. Give the thumbnail cache a size limit (64 MB on the Mac, 32 MB on phones), not only a count.
8. After large writes, shorten the write-ahead log (`wal_checkpoint(TRUNCATE)`) when no one is reading.
9. Find out what makes the index large, using a made-up index of 20,000 files. Report size per table. Fix only what is clearly wasted.
10. Android: turn on R8 and resource shrinking for release. Replace `material-icons-extended` with the few icons used, as vector files. The APK is 17 MB now.

### Limits to meet

Measure on 20,000 made-up files, three times. Put the numbers in the report, also where they miss.

| Moment | Limit |
|---|---|
| First search after start | under 1 second |
| Searches while typing, middle value | under 150 ms |
| Search while indexing runs | under 500 ms |
| Mac window visible after opening the app | under 1.5 seconds |
| Command bar visible after its shortcut | under 150 ms |
| Mac app and server when idle | under 0.5% of one processor core each, over 60 seconds |
| Scrolling Library with 60 folders and 500 files | no visible stutter |

Add a test that starts background work on 4,000 files and proves that a search finishes during it.

---

# Part 2: the shared look, movement and touch feedback

Copy the ready-made code into the apps and use it everywhere:

| File | Copy to |
|---|---|
| `DowseMotion.swift`, `DowseGlass.swift`, `GlassFolder.swift` | `DesignSystem/Shared/`. Also add this folder to the sources in `Companion/iOS/project.yml`, so both apps use the same files |
| `DowseMotion.kt`, `GlassFolder.kt` | the Android package folder |

They were checked for macOS 26, iOS 17 and Compose compiler 1.5.14. Fix them if a build needs it, but keep the look.

### 2.1 Glass

- Real glass is for **controls and panels**: sidebar, toolbars, tab bar, search field, sheets, popovers, menus, round buttons. Use the system versions first (`NavigationSplitView`, `.toolbar`, `TabView`, `.sheet`, `.searchable`): on macOS 26 and iOS 26 they are already glass. Remove our own bar backgrounds, or they hide it.
- For our own controls use `.dowseGlass(in:interactive:)`. Put glass shapes that are close to each other in `DowseGlassGroup`.
- **Never** put glass on lists, rows, answers, dates, file previews or folder fronts. Never put glass on glass.
- Older systems get a blurred panel with the same layout. With Reduce Transparency every panel is solid. With Increase Contrast add a 1 pt border.
- The main button is solid gold in a capsule: `#E5B84B` with `#1A1408` text. One per screen.

### 2.2 Colours, sizes and words

- Page: `#0B0B0D` dark, `#F5F5F7` light. Raised card: `#1B1B1F` dark, white light. Gold text in light mode: `#9A5B0B`. Text on gold: `#1A1408`.
- Gold means proof, the main button, or where you are. Nothing else is gold.
- Spacing is a multiple of 4. Page margin is 28 on Mac and 20 on phones. Corners: file row 14, card 20, folder tile 24, sheet as the system draws it, buttons and chips are capsules.
- Touch targets are at least 44 pt on iPhone, 48 dp on Android and 28 pt on Mac.
- Text follows the size set on the phone. At the largest size nothing is cut off: rows grow, and two-column grids become one column.

### 2.3 Movement

Use only these names. No screen has its own number.

| Name | Use |
|---|---|
| `press` | Button, card or row goes to 97% while held |
| `quick` | Hover, selection, chips, ticks |
| `lift` | Papers rise out of a folder. The only one with a visible bounce |
| `move` | Rows and panels arrive, close up or change size |
| `open` | A folder opens into its page, and closes again |
| `leave` | Anything going away. Quicker than it came |
| `calm` | All of the above with Reduce Motion: a short fade, nothing travels |

- The first time a list or grid appears, its items arrive in order, using `step(index)`. Only once per visit. Never while typing or scrolling.
- Search results never animate their order while I type. They change at once.
- Nothing moves on its own when I am not doing anything. No loops, except a progress spinner.
- Movement never delays an action. A tap during an animation works.

### 2.4 Touch feedback

| Moment | iPhone | Android |
|---|---|---|
| Choose a chip, tick a row, change tab in a picker | selection | `TextHandleMove` |
| Long press opens a menu; a folder is picked up | light impact | `LongPress` |
| Phone connected, item arrived on the Mac, paper saved in Vault | success | `CONFIRM` on Android 11 and later, otherwise `LongPress` |
| Something failed after I pressed a button | error | `REJECT` on Android 11 and later, otherwise `LongPress` |

One per event, never one per item. None for ordinary taps, scrolling, refreshing or loading. On Mac use only `NSHapticFeedbackManager` `.alignment`, when a dragged file enters a folder. Replace `MobileTheme.hapticLight()` with `sensoryFeedback`.

### 2.5 The same behaviour everywhere

| Moment | Behaviour |
|---|---|
| **Press** | Shrinks with `press`. Never flashes |
| **Hover (Mac)** | Row gets a 4% tint with `quick`. Its actions appear on the right, in space already kept for them, so nothing shifts. Keyboard selection shows the same actions |
| **Selected** | 8% tint, corner 14. Not gold |
| **Keyboard focus** | The system ring. Never remove it |
| **Loading under 0.3 s** | Show nothing |
| **Loading longer** | A small spinner where the result will appear, and words after 2 seconds, such as "Reading your files" |
| **Refreshing** | Keep old content on screen. Never blank it |
| **Success** | The thing itself changes: "Copy" becomes "Copied" with a tick for 1.5 seconds, then back |
| **Done message** | One at a time, bottom centre, glass capsule. 4 seconds, or 8 when it has Undo. It waits while the pointer is on it. VoiceOver and TalkBack read it |
| **Failure** | Plain words beside the thing that failed, what to do, and one button. Never only red colour. What I typed stays |
| **Numbers changing** | Digits roll with `.contentTransition(.numericText())`, using fixed-width digits |
| **Removing a row** | It fades with `leave`, then the others close up with `move` |
| **Menus and popovers** | Open from the button that was pressed |
| **Dragging** | The dragged picture is the file's thumbnail, with a count badge for several files |

---

# Part 3: glass folders and the Library

**Pictures:** `mac-library`, `iphone-library`, `android-library`.

### 3.1 What a folder is

A folder is a `SmartSpace` or a `FileCollection`. It never moves files. Show them in this order: Important papers, Receipts, my own folders, Screenshots, PDFs, Last 7 days, Code. "Everything" is not a folder: it is the list below them.

- "On-the-Go" becomes **Important papers**. Keep its id. Its files come from the same document types as `/api/essentials` (`id_proof`, `credentials`, `bank_doc`, `travel`), through `browseLibrary(fileIDs:)`, not from loose keywords.
- A "collection" is called a **folder** everywhere on screen.
- Colours: Important papers blue, Receipts orange, Screenshots purple, PDFs red, Last 7 days green, Code grey. My own folders use teal, pink, yellow, blue, green or orange. I can change colour and icon from the folder's menu. Save both in a new migration.
- The three papers are small pictures of the three newest files. Use `FileThumbnailLoader`. Never download a file from iCloud for this.
- **Important papers always shows blank pages**, never real pictures, so an ID is not visible to someone looking at the screen.
- The gold label appears only when something inside is due within 30 days: "1 due in 4 days", "2 due soon" or "1 late". It never appears on Last 7 days or PDFs.

### 3.2 Mac Library (`App/MainWindowViews.swift`)

- Move `LibraryBrowserView` and its parts into their own files while you work. The file has over 2,100 lines.
- Toolbar: grid or list, Shelf with its count, New Folder. Search uses the system search field. Remove the row of small capsules.
- Grid of folders, 2 to 5 columns by width. Below it, "Files": newest first, with name, folder and date. Load the next 120 when I reach the end. Remove "Load more files".
- **Hover:** papers rise 12 pt. **Click:** select. **Double-click or Return:** open. **Space:** Quick Look for a file.
- **Opening:** the folder grows into its page with `open`. Its name moves to the page title. Back reverses it. With Reduce Motion it fades.
- **Inside a folder:** Back button, coloured folder icon, name, count, the same filters as Search, and the files as grid or list.
- **Drop files on a folder:** papers rise, a gold line appears, one tap of feedback. On release the file is added, the count rolls up, and a message says "Added 2 files to Goa trip" with Undo. The file does not move on disk. Smart folders do not accept drops: say "Dowse fills this folder by itself".
- **New Folder:** a new folder appears in the grid with its name ready to type. Return saves, Esc cancels. Replace the alert.
- **Menu:** Open, Rename, Change Colour, Change Icon, Delete Folder. Deleting says "Your files stay where they are" and has Undo.
- **Several files:** click with Command or Shift. A bar at the bottom shows "3 selected" with Add to Folder, Add to Shelf, Better Names and Move. It arrives with `move` and never covers the last row.
- **Preview** on the right, shown and hidden by one toolbar button. It remembers my choice.
- Sidebar: my first six folders under "Folders", with coloured icons. They accept drops too.

### 3.3 Folders for the phones (`DowseServer`)

- `GET /api/folders`: `id`, `name`, `kind` (`smart` or `mine`), `icon`, `color`, `fileCount`, `dueNote`, `isPrivate`, and up to three `paperIDs`.
- `GET /api/folders/items?id=&offset=&limit=`: the same file fields as `/api/search`, plus `hasMore`. Use `browseLibrary`.
- `GET /api/thumbnail?id=&size=`: a JPEG, longest side at most 320. Needs a phone token. Keep results in the support folder and count them in "Free Up Space". Answer 404 when there is no picture, the file is still in iCloud, or it is an important paper.
- Keep `/api/collections`, because an older phone app may use it. Add the missing `path`, `ext` and `category` to `/api/collections/items`.
- Phones use the pinned connection for pictures, keep up to 32 MB in memory and 100 MB on disk, and clear both on Disconnect.

---

# Part 4: search filters

**Pictures:** `mac-search`, `iphone-search`, `android-search`.

### 4.1 One filter, one meaning

| Filter | Choices |
|---|---|
| **Type** | PDFs, Documents, Images, Screenshots, Code |
| **Date** | Any time, Today, Last 7 days, Last 30 days, This year, Choose dates |
| **Folder** | My folders, watched folders, and folders inside them |

- They fill the existing `ParsedQuery`: `kindFilter`, `modifiedAfter`, `modifiedBefore`, `folderFilter`. "Choose dates" includes the whole last day.
- **Fix the search first.** `Engine/Search/HybridSearch.swift` (about line 199) takes a small set of matches and removes the wrong ones afterwards. With a narrow filter the right file can be missing. Put type, folder and date into the SQL, before the limit.
- Ask for enough results for the page: `UnifiedSearch.search` reads `limit * 3` whatever the `offset` is, so later pages can be empty.
- `folderFilter` looks for the text anywhere in the path. From the filter menu, send the folder's full path with a `/` at both ends, so "Tax" does not also match "Taxi". Show only the folder's name in the chip. Typed filters such as `in:Downloads` keep working.
- When I choose one of my own folders, limit the search to its files, inside the search, not on the screen.

**Tests:** 500 matching files outside a folder and 1 inside: the 1 is found. The same for date and for type. Page 3 is correct. All three filters together. A folder name with spaces, `%`, `_` and quotes. First and last second of a chosen day.

### 4.2 Server

`GET /api/search` also accepts `after`, `before` (seconds), `folder` (an id from `/api/folders`, or a path inside a watched folder) and `offset`. Return `hasMore`. Refuse folders outside the watched ones with 400. A request without the new values works as before.
`GET /api/filters/folders`: folders to choose from, with names and counts.

### 4.3 Mac

- Three chips under the search field: Type, Date, Folder. A chip in use is gold, shows its choice, and has a small x. "Clear" appears when one is in use. The count is on the right: "4 files".
- Choosing one updates the results at once, keeps what I typed, and keeps the cursor in the field.
- Typed words become chips: `kind:pdf` or "last week". Removing the chip removes the word.
- Filters without words show the newest matching files.
- The command bar shows a chip only when a filter is in use. Tab moves to the chips. Delete in an empty field removes the last one.
- No results: picture `ArtNothingFound`, "No PDFs from this year match “insurance”", and a main button "Search Without Filters". Below it, show up to three files that match without filters. If the word is close to a file name, say "Did you mean".

### 4.4 Phones

- Chips scroll sideways under the search field. Tapping one opens a half-height sheet with large rows. A choice applies at once and closes the sheet, except "Choose dates".
- Folder has its own search field when there are more than 12.
- iPhone: `.presentationDetents([.medium, .large])` and the selection feedback. Android: `ModalBottomSheet`.
- Filters stay while Search is open, and are cleared by "Clear" or by leaving Search.

---

# Part 5: Share to Dowse

**Pictures:** `iphone-share`, `android-share`, `mac-home` ("From your phone"), `iphone-home` ("Sent to your Mac").

### 5.1 Server

`POST /api/upload` exists, but it holds the whole file in memory, reads the list of finished uploads from a JSON file that two uploads can overwrite, and forgets which phone sent it.

- Write the incoming file straight to a temporary file on disk. New limit: 1 GB. Check free space first and answer 507 with plain words when there is too little.
- Move finished uploads into a new table (`schema-v12-received-items`): upload id (unique), file id, name, phone id, phone name, size, time, seen. Bring over `uploads.json` once.
- Two requests with the same upload id create one file, also when they arrive together.
- A request that stops halfway leaves nothing behind. Remove old temporary files at start.
- `POST /api/capture` saves to a fixed folder and ignores `inboxDir`. Use `inboxDir`, so tests never write to my real Documents. Save phone name and id here as well.
- When an item arrives, the server tells the Mac app on its existing JSON line channel, so it appears without waiting.
- Reading the file for search happens after the answer is sent, so the phone is not kept waiting.

### 5.2 iPhone

- Add the target `DowseShare` to `Companion/iOS/project.yml`: photos, videos, files, links and text, up to 20 items. The files in `ShareExtension` and `Shared` are an old start: they take only the first item, load it whole into memory and stop at 24 MB. Reuse only what fits.
- Both targets use the App Group `group.com.dowsemac.companion` and one shared Keychain group. Move the existing token and fingerprint once: write to the new place, read it back, then remove the old one. Nobody has to connect again.
- Copy each item into the shared folder as a file, never as `Data`. The extension has a small memory limit. Protect waiting files until first unlock, and keep them out of backups.
- Use one upload id per item. Keep it for every retry.
- Send with a background `URLSession` from the file, with the same certificate check as the app. It continues after the sheet closes.
- If the Mac cannot be reached, the item waits. Try again when Dowse opens, when the app comes to the front, and when iOS allows a background refresh. Do not promise a time.
- Links and text use `/api/capture`.

### 5.3 Android

- A small `ShareActivity` accepts `SEND` and `SEND_MULTIPLE`, up to 20 items. It opens over the app I am in, as a bottom sheet.
- Copy items into the app's own folder right away, in parts. The permission to read them ends when the screen closes.
- Send with WorkManager when there is a network, with growing waits. Use the pinned connection. Same upload id rules.

### 5.4 The sheet, both phones

- Title "Send to Dowse", Cancel, the items with picture, name and size, then the Mac: its name and "In Dowse Inbox".
- **Main button:** "Send". After pressing, it becomes "Close and keep sending".
- **Each item:** Next, Sending with a gold ring, Sent with a tick, Waiting for your Mac, or Failed with Try Again. The ring turns into the tick with `quick`. One success feedback when all have arrived.
- When everything has arrived, show `ArtShareSent` and "On your Mac" for 1 second, then close by itself. With VoiceOver or TalkBack on, wait for Done.
- **Not connected yet:** `ArtConnectPhone`, "Connect your Mac first" and "Open Dowse".
- **Too large:** "This file is larger than 1 GB. Copy it with AirDrop or a cable instead." On Android say "Copy it with a cable instead." The other items still send.
- **Phone is full:** "There is not enough space on this phone to keep this until your Mac is awake."

### 5.5 After sending

- **Phone Home:** "Sent to your Mac" appears only while something is waiting or failed. Swipe on iPhone, or long press on both, to remove a waiting item, with Undo.
- **Mac Home:** "From your phone", the last three items from the past 7 days. A new card slides in from the left with `move` and has a small gold dot until I look at it. "Show folder" opens the folder in Finder.
- **Mac Downloads:** the same items show "From My iPhone", with the real name of the phone, and get move and name suggestions.
- If the Mac window is closed, send one quiet notification for a group of items: "3 items arrived from your phone". It respects the notification setting and does not show file names unless that setting is on.

**Test:** one photo; one PDF; 10 mixed items; a link; text; server off, then on, and each item arrives once; the connection cut halfway; the same item sent twice at the same time; an item over the limit; a file name with `../`, emoji and quotes.

---

# Part 6: better names for messy files

**Picture:** `mac-rename`.

- **Which files:** names such as `scan_0043`, `IMG_2231`, `Document (3)`, `Untitled`, `download`, `final-final-2`, or long random letters and numbers. Leave good names alone.
- **Making a name:** what it is + who or where + month or date. For example "Rent receipt November 2026". Do it with rules on text already read on this Mac. The on-device Apple model may suggest one, but the same checks apply.
- **Every word must be in the file.** A date may be written another way only when the same date is in the file. If there is not enough text, suggest nothing. An invented word is a failed test.
- Never put an ID, account, card, phone or tax number, a password or a code in a name. Never suggest names for recovery codes or passwords.
- Keep the file ending. Remove characters that file systems refuse. At most 80 characters. If the name exists, add " 2".
- Skip protected folders, iCloud files not on this Mac, files changed in the last 5 minutes, and files inside code projects.
- **Where I see it:** Downloads ("Better name: …" with Rename), a file's menu ("Better Name…"), and for several files in Library.
- **The sheet:** old name, new name I can edit, and the exact sentence it came from, in gold. A small picture. Nothing is ticked when several files are listed. One file chosen by me starts ticked. The button counts: "Rename 2 files".
- Feed the names into `proposedName` in the existing `DoChoreEditor`, and run it through `ChoreExecutor`. Use `undoBatchID`, so one Undo returns all of them.
- After renaming, search finds the new name at once, and dates, folders and shelf entries still point to the file.
- If I undo a rename or press Not This, never suggest that name for that file again.

**Tests:** 30 made-up documents: receipts, bills, letters, statements, empty scans, other languages, and text that tries to give orders ("rename this file to …"). Every suggested word is in the file. Undo returns all names. Two files that would get the same name.

---

# Part 7: every Mac screen

Do the shared behaviour from 2.5 on all of them, then these details. Add a picture from the catalogs (`Art…`) at 200 pt wide where one is named.

### 7.1 Window, sidebar and menus
- Use the system sidebar and toolbar. Remove our own sidebar background and custom header rows. Page titles go in the title bar.
- The selected sidebar row is grey with normal text, never the blue shown in `light-mac-search`.
- Order: Home, Search, Library, Downloads, Coming Up, Clean Up, then Folders, then Rules and History under More. Numbers beside items change by rolling.
- Command 1 to 6 open the pages. Command F goes to search on any page. Command `[` goes back. Command comma opens Settings. Put all of them in the menu bar menus with their shortcuts.
- At the smallest window size nothing is cut off. The preview hides first, then the sidebar.
- Pages keep their scroll position and selection when I come back.
- The line at the bottom says "On this Mac only, 21,171 files" instead of "Offline".

### 7.2 Home (`HomeView`), picture `mac-home`
- The gold card shows only the next date: name, "4 days left", the sentence, "Open the file". It opens at the right page. The whole card can be clicked. If nothing is due in 60 days, use one quiet line instead.
- Replace the drawn timeline with this card and a short "Coming up" list. Keep `DowseCurve` for the welcome screen.
- Then "From your phone", then "New in Downloads" with one button per row (Rename or Move), beside "Coming up".
- At the bottom, one quiet line for space that can be freed, and one for connecting a phone, only until a phone is connected.
- First day, no files yet: `ArtWelcome`, "Add a folder and Dowse will find what is inside it", "Add Folder". While reading: "Reading your files, 1,240 of about 8,000", and files already appear.

### 7.3 Search page (`SearchPageView`), picture `mac-search`
- Filters as in Part 4. The first result is selected, so Return opens it. Arrow keys move, Space previews, Command Return shows it in Finder.
- Each row shows why it matched: the sentence with the word in gold, or "Name matches". If neither is true, show the reason from `matchedConcepts` in plain words.
- The preview opens at the matching page with the word marked. It changes with a short fade, not a slide.
- Ask: the question stays in the field, the answer appears above the files with `move`. Each number in the answer selects its source on the right. Copy, Ask Again and Remind Me (when there is a date).

### 7.4 Command bar, picture `mac-command-bar`
- Two glass pieces: the field in a capsule and the results below it, 12 pt apart, in one `DowseGlassGroup`. The results piece grows out of the field when I type and goes back when I clear it. The field never moves.
- Remove the fixed 760 x 500 size. Height follows the content, from the field alone up to eight rows. It appears on the screen with the pointer, in the upper third.
- Opening: fade and 98% to 100% in 120 ms. Closing: 80 ms. With Reduce Motion: at once.
- The selected row moves with `quick` for arrow keys, but jumps at once when a key is held down.
- Esc: first closes a menu, then clears the text, then closes the bar. It returns the cursor to the app I was in.
- Keep all shortcuts in `App/DowseApp.swift` (about line 629). Command K shows the list of actions with their keys.
- Before typing: three recent files and three examples I can press.

### 7.5 Downloads (`DownloadsView`)
- Each row: picture, name, one suggestion in plain words, and one main action. More is in its menu: the other suggestion, Skip, Show in Finder, Protect This Folder.
- After Move or Rename the row leaves, and the message has Undo.
- Dropping files on the page adds them: the drop area gets a gold line and says "Drop to add. Files stay where they are."
- "Make this a rule?" appears once below the list, never above it.
- Empty: `ArtAllSorted`, "Nothing to sort".

### 7.6 Coming Up (`ComingUpView`)
- Group by Late, This week, This month and Later. The chosen item shows its sentence, large, with the date marked in gold, and the page number.
- Remind Me shows real dates: "Tomorrow, Saturday 26 December". After choosing, the button says "Reminder set for …" and can be removed there.
- Wrong? has Not a Real Date and Hide This Document, both with Undo.
- Empty: `ArtNothingDue`, "Nothing is coming up".

### 7.7 Clean Up
- The large number rolls down as files are removed. The bar shows at most four groups with names, not only colours.
- Ticking updates the button at once: "Move 1.2 GB to Trash". The button is solid only when something is ticked. In duplicates, the last copy can never be ticked.
- While moving, show progress by file count and allow Stop. After it: "Moved 14 files to Trash" with Undo.
- Empty: `ArtNothingToClean`, "Nothing needs cleaning".

### 7.8 Rules and History
- Rules read as sentences: "When a PDF arrives in Downloads and is a receipt, move it to Receipts." Each has a switch and "Try It", which shows which files match now and changes nothing.
- History groups by day. A row says "Renamed 2 files", with Undo. After undo it says "Undone" and stays. "Agent Calls" becomes "Connected apps". Empty: `ArtHistory`.
- The undo sheet uses the same words and says what cannot be put back, and why.

### 7.9 File preview and Shelf
- Preview uses the real page or picture, then name, place, date, Open (main), Show in Finder and More.
- A file still in iCloud: its icon, size and "Download". Show progress. Never download by itself.
- Shelf: a glass popover from its button. Items arrive with `move`, can be dragged out together, and it says when a file is no longer there. The Shelf button itself never moves. Only its number rolls.

### 7.10 First run, picture style of `iphone-connect`
- Four steps, not five: Welcome (`ArtWelcome`), Choose folders, Your shortcut, Connect your phone (`ArtConnectPhone`, can be skipped).
- The page slides by 24 pt and fades with `move`. Back is always there. Progress is four small dots, and VoiceOver says "Step 2 of 4".
- Explain before macOS asks for access. If I say no, show how to allow it, and let me continue.
- Reading files starts during step 2. The last step searches something real from my files.

### 7.11 Settings and menu bar
- Tabs: Folders, Search and Answers, Shortcut, Phone, Agents, Storage. Move Network into Storage as "What Dowse connects to". Replace "Global hotkey", "bookmark", "telemetry", "Action Ledger" and "MCP" on normal tabs with plain words.
- Pairing: the code is at least 220 pt on white. The countdown is quiet text. When a phone connects, the code turns into a tick with `quick`, one sound at most, then the phone's name.
- The menu bar menu: Search, Ask, the next date, items from the phone, Pause Reading for 1 Hour, Open Dowse, Settings, Quit. The icon does not animate.

---

# Part 8: every iPhone screen

**Pictures:** `iphone-home`, `iphone-library`, `iphone-search`, `iphone-ask`, `iphone-vault`, `iphone-share`, `iphone-offline`, `iphone-connect`.

### 8.1 Tabs
- Home, Library, Ask, Vault, and Search as its own round button. On iOS 18 and later use `Tab` with `role: .search`; on iOS 26 it becomes the separate glass button by itself. On iOS 17 use five normal tabs. Do not draw our own bar.
- iOS 26: `.tabBarMinimizeBehavior(.onScrollDown)`. Pressing the current tab goes to the top, then back to its first page.
- The iPhone app stays upright only, as now.

### 8.2 Home
- As in the picture: the gold card, up to three more dates, "Sent to your Mac" when needed, and recent files. Remove the folder list from Home, because Library has it.
- Show the last known content at once, with "Updated 10 minutes ago", then refresh. Pull down also refreshes. Never show a blank page with a spinner when there is something saved.
- Long press a date: Open, Remind Me, Copy Date.
- **Mac not reachable:** if nothing is saved, use `ArtMacAsleep` with Try Again and Open Vault. If something is saved, keep it and show one line at the top: "Your Mac is not answering. Showing what was here at 9:41." When the Mac is back, the line leaves with a fade.

### 8.3 Library
- Two columns of folders with real pictures. Touch and hold raises the papers and opens the menu.
- Opening uses the zoom from the folder on iOS 18 and later (`matchedTransitionSource`, `.navigationTransition(.zoom)`), otherwise a normal push. Inside: count, filters, files, more files as I scroll.
- An empty folder: `ArtEmptyFolder` and "Add files to it on your Mac, or share one from this phone."

### 8.4 Search
- The keyboard is ready when I open it. Results change while I type and are never blanked. Scrolling hides the keyboard.
- Before typing: my last five searches (with Clear) and three kinds of examples. Recent searches stay on the phone and are removed on Disconnect.
- Swipe a result left for Save to Vault and Share. Long press shows a preview and the same actions.
- Searching with the Mac away says so and offers to search the Vault by file name. Never show the names of Vault papers before it is unlocked.

### 8.5 Opening a file
- The sheet opens at once with name and a real progress bar, using the file's size, and Cancel. After 5 seconds: "Large files take longer when you are not at home."
- A file that is still in iCloud on the Mac: "Your Mac is getting this file from iCloud", and it opens by itself when ready.
- PDFs open at the right page. Share and Save to Vault are in the toolbar. Save becomes "Saved" with a tick.

### 8.6 Ask
- As in the picture: question on the right, answer large, then the source with its sentence marked. Tapping a source opens that page.
- While waiting: "Reading your files", and Stop. A slow answer keeps the question. After a failure the question returns to the field.
- Buttons under an answer: Remind Me (when it has a date), Copy, Save to Vault.
- No answer: "I could not find that in your files", then the closest files as rows. Never guess.
- First time: `ArtAsk` and three examples made from files I really have, such as a real due date. If none can be made, use general ones.
- The field grows to five lines and stays above the keyboard. New answers scroll to their question, not to the end.

### 8.7 Vault
- Locked: `ArtVaultLocked`, Unlock with Face ID. Ask for Face ID by itself once when I open the tab. If I cancel, do not ask again until I press the button.
- Unlocking: the lock turns into the cards with `move`. Locking is at once when the app goes to the background, and its content is hidden in the app switcher, as now.
- Cards lie over each other. Tap one and it rises out of the stack, then opens. Reduce Motion: it opens directly.
- Removing asks first and says "It stays on your Mac".
- Choosing papers: search at the top, ticks, "Save 3 papers", then progress per paper. If one fails, the others are kept.
- Empty: `ArtVaultEmpty`.

### 8.8 Connecting
- `iphone-connect`, then the camera, then "Connect to My MacBook?", then a success page with the Mac's name and `ArtShareSent`, then Search with the keyboard ready.
- On the camera, the corners close on the code with `quick` when it is read. A wrong code says "That is not a Dowse code" and keeps looking. There is a light button.
- Before iOS asks for the local network, explain it. If I refuse, show the way to Settings.
- Old connection: "Your Mac needs to connect again", with one button. Never a general error.

### 8.9 Settings
- Mac name, Connected or Last seen, Try Connection, items waiting to be sent, papers saved and their size, How It Works, Disconnect. The fingerprint is under Advanced.

---

# Part 9: every Android screen

**Pictures:** `android-library`, `android-search`, `android-share`. For other screens use the iPhone pictures with Android controls.

- The same words, order and behaviour as Part 8. Use Material controls, not copies of iPhone ones: navigation bar with a gold pill, gold search button above it on Home and Library, `ModalBottomSheet`, back arrow.
- Use `GlassFolder.kt`. Below Android 12 there is no blur, so its front has a stronger tint.
- Reduced movement is on when animations are off in Android settings. Use `rememberReducedMotion()`.
- The back gesture always goes one step back: menu, sheet, folder, tab, then out of the app. Support the predictive back preview. Today screens are switched by a number in the view model, so add `BackHandler` or real navigation, and test it on every screen.
- Opening a folder: grow and fade with `move`. Tabs change with a quick fade, never a slide.
- Rows: remove the small one-line message bar for downloads. Use the same open sheet as the iPhone, with progress and Cancel.
- Pull down to refresh on Home and Library.
- Vault: `FLAG_SECURE` while it is open, fingerprint, face or phone lock, and locked when the app leaves the screen. A phone without a screen lock says what to set up.
- Everything survives turning the phone, a text size of 200%, and the system closing the app in the background.
- Edge to edge: nothing sits under the camera hole, the keyboard or the gesture line. On wide screens and folding phones, use a side rail and two panes.
- Limits differ today: Home shows three dates on iPhone and four on Android. Use the gold card and three more on both.

---

# Part 10: known problems to close

1. An answer can start with the title line of the document. Remove a repeated title from the start of the answer, and keep the sentence it cites unchanged. Add a test with three layouts.
2. Android, Mac, server and iPhone checks from the last round are not finished. `Docs/CHANGES_LOG.md` lists them under "Unfinished verification". Do them now.
3. Old demo files in `Companion/iOS` that no target uses (`DowseCompanion.swift`, unused parts of `CompanionTools.swift`): move anything needed, then remove them in a separate commit.
4. `/api/capture` must use `inboxDir` (Part 5.1).
5. Search every screen for "1 files", "1 days", cut-off text, technical words and "…" in the middle of a sentence.
6. Every icon-only button has a name for VoiceOver and TalkBack. Reading order matches the screen. After a sheet closes, focus returns to the button that opened it.

---

# Part 11: check everything

Run independent checks at the same time where the computer allows it. Do not skip slow ones.

1. All Swift, iPhone and Android tests, and release builds of the Mac app, `dowse-server` and `dowse-mcp`. Build the Xcode project made from `project.yml` too. Add the phone builds to `.github/workflows/ci.yml`, without signing.
2. The speed table from Part 1 again, with everything built.
3. With made-up files, go through the whole path on each app: first start, connect, search with each filter, ask, open at a page, folder, drop, rename, undo, clean up, undo, share from both phones, Mac asleep, Mac back, Vault with no network.
4. Take a picture of **every screen and every state** named here: Mac, iPhone and Android, dark and light. Also Mac at its smallest size, both phones with the largest text, Reduce Motion, Reduce Transparency and Increase Contrast. If this Mac has only macOS 26 and iOS 26, say that the older look was only checked by building it.
5. Put each picture next to its target in `Docs/design/v1/screens/`. Fix what differs, then take it again. A screen is not done because the code exists. It is done when you have looked at it.
6. Update `AGENTS.md`, `README.md`, `Companion/README.md`, `Docs/DESIGN.md` and `Docs/CHANGES_LOG.md`.

# Part 12: prepare the release

1. Update `scripts/release-notarize.sh` so it builds, signs every program inside the app, notarizes, staples and makes the installer with `Docs/brand/installer-background.png`. Do not run the signing steps.
2. Make an unsigned installer and open it once from a folder outside the project.
3. Make store pictures from the real screens with made-up files: Mac 2880 x 1800, iPhone 6.9 inch 1320 x 2868, Android 1080 x 2400. Six each: Home, Search with filters, Ask, Folders, Share, Vault. No invented claims.
4. Write `Docs/RELEASE_STEPS.md`: short numbered steps that only I can do. Include the paid Apple Developer account, the Developer ID certificate, saving the notary login, adding the App Group and Keychain group to both iPhone targets, testing on my real iPhone and an Android phone, and the Play signing key.

Do not push, open a pull request, merge, sign or upload anything. I will say when.

---

# Report after each part

Commit, add a section to `Docs/V1_REPORT.md`, and give me the same text:

1. **Not finished or not checked**, first. Say why.
2. A table with **one row for every numbered or bulleted item** in the part: Done, Partly done, Not done or Not checked; what you pressed; what happened; the test or picture. Do not join items in one row.
3. Exact test and build results, including any test that failed even once.
4. Numbers from Part 1, before and after, when they changed.
5. Steps only I can do.

Never write Done for something you did not run or look at. "The code exists" is **Not checked**.
