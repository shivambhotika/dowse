# Dowse: finish the remaining work

You are continuing **Dowse**, a working local-first macOS app with a companion server, iPhone app, Android app and browser extension. Build only what is listed here, on top of the existing code. Do not start over, and do not redesign finished screens.

Repo: `~/Developer/local-mac-brain`. Never edit the copy on the Desktop.

Work through the phases in order. Commit after each phase and carry on without waiting for me. If you run low on context, stop at the end of a phase and say which phase is next.

---

## Step 0: protect the current work

1. Read `AGENTS.md`, `Docs/DESIGN.md` and this file. `AGENTS.md` is partly out of date (branch, version, test count). When it disagrees with the code, trust the code.
2. Run `git status` on `improve-core-experience`. It has finished, reviewed, uncommitted changes. Build, run the tests, then commit them unchanged: `Core experience: checks, bug fixes and UI polish`.
3. If the tests fail at this point, stop and tell me. Do not "fix" that work first.
4. Create the branch `finish-remaining` from that commit. Do not push, open a PR or merge.

## Already finished: do not rebuild

- The Command Bar: search, answer cards, Ask, Do editor, preview, action menu and keyboard handling.
- Inbox, Library, Cleanup, Rules, History and the undo sheet.
- `UnifiedSearch`, `SearchFilters`, `FactFinder`, `AnswerCardExtractor`, `AskEngine`, `ChorePlanner`, `ChoreExecutor`, `DoChoreEditor`.

Change these only where a phase names them.

## Rules for every phase

1. `UnifiedSearch` is the only search engine. No surface gets its own ranking.
2. Moves, renames and Trash go through `ChoreExecutor` / `ActionLedger`: preview first, Trash only, undo available.
3. `App/`, `Engine/`, `Models/` and `Actions/` must not import `Network` or use `URLSession`, sockets, `Data(contentsOf:)` or `String(contentsOf:)`. The `NetworkGate` audit test must keep passing, and you must not weaken it. Server networking stays in `DowseServer/`.
4. Always write an explicit `AND` between FTS5 groups. Never use `NLEmbedding.sentenceEmbedding`. Keep `busyMode = .timeout(10.0)`.
5. No cloud, accounts, telemetry or new paid services.
6. Never print the contents of my personal documents, tokens or keys. Use generated files in temporary folders for tests.
7. My installed Dowse may be running on port 7842 with my real data. Do not stop it, replace it or write to `~/Library/Application Support/Dowse`. Test on another port with a temporary database and support folder.
8. Database changes are new migrations. Never edit an old one. Check the latest migration name first.
9. Slow work stays off the main thread. Use the existing `BlockingWork` helper where it fits.
10. Every new target or file must build with both `Package.swift` and `project.yml`.

**Look and wording:** use `DesignSystem` colours, fonts and `PrimaryButtonStyle`. Ore gold is only for matches, citations, active filters, modes and undoable primary actions. Green is positive, amber is a suggestion or conflict, red is destructive. Use short, plain sentences. Everything must work in dark and light, by keyboard, with VoiceOver and with Reduce Motion.

---

## Phase 1: safe pairing and a reliable server

### What is wrong now (`DowseServer/main.swift`, `App/SettingsViews.swift`)

- Without Tailscale, the ready URL is `127.0.0.1`, so the QR cannot work from a phone on Wi-Fi.
- The pairing code never expires, works many times, has no limit on wrong guesses, and is passed as `--code`, which other processes can see.
- Traffic is plain HTTP, so on Wi-Fi the token and files are readable by others on the network.
- `sessions.json` stores raw tokens. Devices cannot be listed or removed.
- Every response has `Access-Control-Allow-Origin: *`, and `/api/capture` accepts any localhost request, so any website open on the Mac can write notes.
- `handleConnection` reads once, up to 65,536 bytes. Split or larger requests break.
- `/api/file` loads whole files into memory and puts the raw file name in a header.
- `CompanionServerController` belongs to the settings tab. Check whether leaving the tab or quitting leaves an orphaned server holding the port.
- The controller parses each pipe read as one complete JSON object, which fails if output is split.

### 1.1 Shared, testable logic

Create a small library target `CompanionCore` (Foundation and CryptoKit only, no networking) for:

- `PairingLink`: builds and parses the QR link.
- `PairingManager`: codes, expiry and attempt limits, with an injectable clock.
- `SessionStore`: paired devices.
- `HTTPRequestParser`: incremental parsing.
- `AddressPicker`: chooses usable addresses from a supplied list of interfaces.

`DowseServer` and `App` both use it. Add a test target for it.

### 1.2 Pairing

- Each pairing session has a random 128-bit secret for the QR and a 6-digit code for typing. Both last 5 minutes and stop working after one successful use.
- Five wrong attempts cancel the session. The Mac then shows "Too many attempts. Create a new code." Compare secrets in constant time.
- Pairing is closed unless the Mac is showing a code.
- Link format, with every value percent-encoded through `URLComponents`:
  `dowse://pair?v=1&id=<server id>&name=<Mac name>&u=<address>&u=<second address>&s=<secret>&fp=<certificate SHA-256>`
- Offer the Wi-Fi/Ethernet address first and Tailscale second. Ignore loopback, link-local, virtual machine and other VPN interfaces. If there is no usable address, show no QR and say "Connect this Mac to Wi-Fi to pair a phone."
- Refresh addresses when the network changes.
- `POST /api/pair` returns the token, server ID, Mac name and expiry. Errors are distinct: wrong code, expired, too many attempts, pairing closed.

### 1.3 Encryption

- Native apps use HTTPS. On first use, create a self-signed certificate that stays the same across launches. Store its key in the support folder with `0600` permissions, not in my login keychain. macOS includes `/usr/bin/openssl`. If you use `SecPKCS12Import`, check the SDK for the memory-only import option.
- Phones trust only the certificate whose fingerprint was in the QR. With manual pairing, both screens show the same first 16 fingerprint characters, in groups of four, and the phone asks "Does this match your Mac?" before it sends the code.
- The browser version of the phone app cannot pin a certificate. Serve it over HTTP only on localhost and Tailscale by default. Add an off-by-default setting, "Allow phone browsers on Wi-Fi", with the note "This connection isn't encrypted. Use it only on a network you trust."
- If HTTPS cannot be made to work, stop this phase and report why. Never silently fall back to HTTP.

### 1.4 Devices and requests

- Store only a SHA-256 hash of each token, with device ID, name, type, created, last seen and expiry. Write the file atomically with `0600` permissions.
- Tokens last 30 days and renew while the device is in use. Removing a device takes effect on its next request.
- Old pairings stop working. The phone must say "Pair with your Mac again", not show a generic error.
- Remove `Access-Control-Allow-Origin: *`. Reject unexpected `Host` values to prevent DNS rebinding.
- `/api/health` without a token returns only `ok`, version and server ID. File count, host name and Tailscale address need a token.
- Accept tokens only in the `Authorization` header. Where a browser needs a direct file link, use a one-file ticket that expires in 60 seconds.
- Read requests until `Content-Length` is complete. Limit headers to 32 KB and JSON bodies to 1 MB, with a 15-second timeout. Return 400, 408 or 413 correctly. Handle non-ASCII bodies split in the middle of a character.
- Stream files in chunks and support `Range`, so video can seek. Encode download names safely, including quotes, line breaks and Unicode.
- `/api/capture` always needs a token.
- Phone search must follow the Mac's `semanticSearchEnabled` setting. Check this; the setting currently appears only in the app.

### 1.5 Server lifetime

- Move the controller into one app-wide object owned by `DowseAppState` or `AppServices`.
- Control the server with JSON lines over stdin/stdout: start pairing, cancel pairing, list devices, remove device, status. Never pass a secret as an argument. Buffer output until a full line arrives.
- When managed by the app, the server exits when stdin closes, so it cannot outlive Dowse. Keep standalone use working: it prints a code to its own terminal. Update `AGENTS.md` for the removed `--code`.
- Add `--support-dir` so tests never touch real data.
- If the port is taken, say what happened and offer the next free port. The QR carries the real port.
- Add "Keep phone access on" (starts with Dowse) and "Open Dowse at login" (`SMAppService`). Both start off.
- Restart after a crash at most three times, then show the error and a Retry button.
- Advertise `_dowse._tcp` with Bonjour using only the server ID, so phones can find the Mac after its address changes. Do not advertise the Mac's name or file count.

### Tests

Link round trip with spaces, `&`, Unicode and IPv6; expiry; single use; lockout; removed device; hashed storage and file permissions; split and oversized requests; hostile file names; Range requests; missing token; wrong Host and Origin; address selection. Add one end-to-end test that starts the real server on a random port with a temporary folder, pairs over HTTPS, searches, downloads, removes the device and gets 401.

---

## Phase 2: phone pairing on the Mac

Replace the contents of `PhoneTailscaleSettingsTab`. Delete the unused `PhoneSettingsTab` ("Pairing unavailable"). The same pairing view is reused in Phase 5.

**No phones yet:** title "Use Dowse on your phone", one sentence, and one primary button, "Connect a Phone".

**Pairing:**
- A QR code of at least 220 pt on white in both themes, with a quiet margin and sharp edges.
- "Scan with the Dowse app or your phone's camera."
- The 6-digit code as `482 917`, under "Can't scan?", with the address and fingerprint.
- A quiet countdown. When it ends, the QR dims and "Create New Code" appears.
- When the phone connects, replace the QR at once with a green check and "Asha's iPhone is connected" (using the real device name), then Done.
- Closing the view or pressing Esc cancels pairing.

**Phones connected:** one row per device with its name, "Active now" or "Last used yesterday", and Remove. Confirm removal with: "This phone will lose access. Files already saved in its Vault stay on the phone."

**Connection:** say plainly whether it works "On this Wi-Fi" or "Anywhere with Tailscale". Put addresses, port, the browser setting and fingerprint under "Advanced". Show clear states for no network, port in use, blocked by the macOS firewall, and server stopped.

Add fixtures for every state to `App/FixtureCapture.swift`.

---

## Phase 3: iPhone app

The real app is `Companion/iOS/DowseMobile/`. `DowseCompanion.swift` and `CompanionTools.swift` belong to an older demo that the current `project.yml` does not build. Reuse its `DataScannerViewController` scanner and share extension.

### 3.1 Onboarding by QR

1. **Welcome:** "Find anything on your Mac, from your phone." Primary button: "Scan Code on Mac". Secondary: "Enter Code Instead". Include one line showing where the code is: Dowse on your Mac > Settings > Phone.
2. **Camera:** ask only after the tap. If denied, show Open Settings and Enter Code Instead. Add a torch button. Hide scanning when the device or Simulator does not support it.
3. **Scan:** give a light haptic and stop after the first valid code. For another QR, say "That isn't a Dowse code" and keep scanning.
4. **Confirm:** "Connect to <Mac name>?" Accept only private-network or Tailscale addresses. Never pair without this tap, including when a link opens the app.
5. **Connect:** try the addresses at the same time and keep the first that matches the fingerprint. Explain Local Network permission just before iOS asks.
6. **Done:** open Search with the keyboard ready and three examples: a file name, a kind and a question.

Also:
- Register the `dowse` URL scheme and handle `onOpenURL` on cold and warm start. The system Camera app must be able to open the link.
- Add `NSCameraUsageDescription` and `NSBonjourServices` in `project.yml`.
- If the app is already paired with another Mac, ask before replacing it.
- Send the device's model name. iOS may hide the personal name, so let me rename a phone on the Mac.

### 3.2 Connection and storage

- Move the token and fingerprint to the Keychain (`AfterFirstUnlockThisDeviceOnly`). Delete the old `UserDefaults` token.
- Remove the hardcoded `http://192.168.1.4:7842`.
- Remove `NSAllowsArbitraryLoads` if pinned HTTPS works with narrower exceptions. If it does not, report the exact reason.
- Check HTTP status before decoding anything. Give each case its own message: Mac unreachable, access removed or expired, iCloud file still downloading, server error.
- Retry addresses in this order: last working, other saved addresses, Bonjour lookup by server ID.
- When offline, show "Can't reach <Mac name>. It may be asleep or on another network." with Retry. Keep the last results visible and marked as old.
- Cancel old searches so a slow response never replaces a newer one.

### 3.3 Vault fixes (`EssentialsVault.swift`)

- **Security bug:** if the phone has no passcode, `unlock()` currently opens the Vault. Keep it locked and say "Set a passcode on this iPhone to use the Vault."
- Lock when the app goes to the background, and cover the content in the app switcher.
- Sync skips any file it already has, so changed files stay old forever. Compare a version, size or modified date, then replace safely.
- Clean file names before using them in paths. Delete temporary copies, including after errors.
- Report iCloud skips and failed downloads separately. They are counted together now.
- Exclude the Vault from device backup.
- When disconnecting, ask whether to keep or delete saved files.

### 3.4 Everyday use

- Open files in Quick Look, on the matched PDF page where possible. Add Share and Save to Files.
- Show Ask citations as tappable rows that open the source.
- Match the Mac's result rows: name, friendly location, matched text, page and iCloud state.
- Support Dynamic Type, VoiceOver, dark and light.
- **Share to Dowse:** add the share extension for files, photos, links and text. Queue items in an App Group and send them when the Mac is reachable. Show Waiting, Sent and Failed with Retry. Do not lose or duplicate items. Send each with a stable ID.
- Add an authenticated upload endpoint for this. Stream to a temporary file, limit it to 100 MB, clean the name, never overwrite, then move it into `~/Documents/Dowse Inbox/` and index it through the normal single-file pipeline. Move `/api/capture` to the same pipeline and check that one capture never creates two index entries.

After the useful parts are ported, delete the unused demo files in a separate commit.

---

## Phase 4: Android and browser extension

**Android:** give it the same QR flow, wording, pinned HTTPS, address retry and error messages.
- Add a `dowse://pair` intent filter and handle cold and warm start.
- Prefer a scanner that works offline and without Google Play services. Explain any added library.
- Store the token with an Android Keystore key, not plain `SharedPreferences`.
- Remove `usesCleartextTraffic="true"` and the placeholder `100.x.y.z` address.
- Download files with the `Authorization` header and open them through a `FileProvider`. A token must never appear in a URL.
- Add recent files and Share to Dowse. Keep search state across rotation.
- `CompanionTools.kt` already has a `PairingCameraDialog` and an Inbox screen from the older demo. Check what is used, reuse what helps, then remove the rest in its own commit.

**Browser extension:**
- Pair once with the 6-digit code over localhost and store the token in extension storage. Remove it on 401 and ask to pair again.
- Capture the title, URL and selected text. Show Saved, Dowse isn't running, and Pair again as different states.
- Handle pages where scripts are not allowed, such as browser settings, without an error.
- Add a keyboard shortcut and a right-click "Save to Dowse" item.

---

## Phase 5: first run on the Mac

`FirstRunView` (`AppUI/FirstRun.swift`) and `FirstRunContainer` (`App/HistoryAndUndo.swift`) show placeholder text such as "Recommended" instead of real information. Keep the look and rebuild the flow:

1. **Folders:** Downloads, Desktop, Documents and Add Folder. Do not read any folder yet, because macOS would show several permission prompts at once.
2. **Access:** after Continue, check the chosen folders one at a time. Show the real file count as it grows. For a denied folder, show "Dowse can't read this folder", Open System Settings, Try Again and Skip. Do not ask for Full Disk Access.
3. **Privacy and shortcut:** combine these. Say that everything runs on this Mac. Let me press the shortcut to test it, and show a check when it works.
4. **Phone, optional:** the Phase 2 pairing view with an equally visible "Not Now". Do not start the server unless I choose to connect.
5. **Ready:** live indexing progress and a search field that already works. Suggest searches from files that have really been indexed. If indexing is paused, give the reason, such as low battery. "Start Using Dowse" is always available.

- Give time estimates only when they come from measured speed. Otherwise show counts.
- Save progress so quitting halfway resumes at the same step.
- Skipping all folders must lead to a useful empty state.
- One folder failing must not lose the others.
- Add "Run Setup Again" in Settings. It keeps existing folders, rules, history and phones.
- For existing users, do not reopen setup. Show one dismissible Inbox card: "Use Dowse on your phone".

---

## Phase 6: Coming Up (Document Radar)

`ProactiveEngine.documentRadar` lists important documents with any printed month. That month is not proof of an expiry date. Build a list that can be trusted.

- Add a migration for dated facts: file, kind (expires, renews, payment due, ends), date, page, exact sentence, and the file version it came from.
- Extract dates with the existing `FactFinder` and `AnswerCardExtractor` claim logic. The sentence must say what the date means.
- Leave out ambiguous dates, such as `03/04/2026` without other evidence. Leave out conflicting dates within a file. Never guess a year.
- Run in the background after indexing, in batches that can resume. Remove facts when a file changes or is deleted.
- **Inbox section "Coming Up":** Overdue, Next 30 days, Later. Each row shows the document, "Expires 14 Mar 2027", and the source page. Clicking opens that page with the sentence highlighted.
- Row actions: Remind me later, Not a real date, Hide this document. Remember these choices after reindexing.
- Do not show ID, account or card numbers in rows.
- Show nothing when there is nothing to show. Never fill the section with undated files.
- Command Bar: "what expires soon" and "bills due this month" use the same data.
- Notifications are local, off by default, and requested only when I turn them on. They say "A document expires in 30 days" without its name unless I allow names.
- Return the same data from `/api/proactive` and show it on both phones.

Tests: real expiry, issue date only, birth date, copyright year, two conflicting dates, ambiguous format, past date, changed file, deleted file, and dismissed item after reindex.

---

## Phase 7: improvements across the app

**Settings**
- Replace blue `.borderedProminent` buttons with the app's button styles.
- Rewrite technical text. "Write-Ahead Log (WAL)" becomes "Temporary index data"; "Undo Snapshots (APFS clones)" becomes "Undo copies"; "Optimize & Clean Cache" becomes "Free Up Space". State what will be removed before removing it.
- Check every tab at the smallest window size and with long folder names.

**Search and Library**
- The search row can show a different page from the answer card above it, such as 5 and 4. Use the answer's page for that file's row.
- The first search after launch took about 2 seconds on a copy of my index, and later ones 5 to 156 ms. Find the cause, then warm it in the background without slowing launch. Report before and after.
- Captures show an unused strip of about 38 pt at the right edge of the Library preview. Check in the real window. Fix it if it is real.
- For iCloud-only files, show "In iCloud" and a Download button with progress and failure. Explain "Keep Downloaded" once in Library.
- Clear old wrong document types, such as licence text files tagged as driving licences, with a one-time background recheck.

**Small details**
- Every empty state says what to do next. Every error says what happened and offers an action.
- Remember window size, sidebar section, Library view and sort order.
- Add relative dates with the exact date on hover, and correct singular and plural everywhere.
- Show a brief confirmation after Copy, Reveal and Move, without blocking typing.
- Menu bar: Open Dowse, indexing status, Pause/Resume Indexing, Phone access status, Settings, Quit.
- Help menu: Keyboard Shortcuts, Run Setup Again, Copy Diagnostics. Diagnostics contain versions, counts and error types, never file names, paths, searches or addresses.

**Better matching by meaning: investigate only**
- Check whether `bge-small-en-v1.5` can be used correctly through `CoreMLEmbeddingProvider`, including its tokenizer and vector size against the stored 512-dimension vectors.
- Compare it with the current method on a generated set of at least 40 queries. Report accuracy, speed, memory and download size. Do not change the default, install packages or download a model without my approval.

---

## Phase 8: final checks and documents

- Update `AGENTS.md`, `README.md`, `Companion/README.md`, `Docs/DESIGN.md` and `Docs/ACCESSIBILITY.md` to match the code. The current Companion README wrongly says that live pairing is pending. Remove claims you did not verify, and leave personal document names out.
- Add iPhone Simulator and Android debug builds to CI, without signing.
- Review `scripts/release-notarize.sh`: sign nested programs first, avoid `--deep` for signing, read the version from one place, and fail clearly when the certificate is missing. Do not run it. It needs my Developer ID certificate.
- Do not replace the app in `~/Developer/Dowse-Release`. Give me the exact commands to install the new build.

## Done means

- All Swift tests pass, including the audits. Release builds of `App`, `dowse-server` and `dowse-mcp` succeed.
- The iPhone app builds and runs in Simulator. The Android debug build succeeds, and runs in an emulator if one is available.
- Searches through the real `dowse-server`, using a temporary database, return the expected files.
- You looked at screenshots of every new or changed Mac and phone screen, in dark and light. Fix what looks wrong before you report.
- A phone camera scan can only be tested on a real phone. List it as not tested, with short steps for me to try.

## Your final report

1. What changed, by phase, with commit hashes.
2. Exact test and build results, copied from the output.
3. Before and after times for the first search.
4. What you did not finish or could not test. Do not call anything done without having checked it.
5. Any decision you need from me.
