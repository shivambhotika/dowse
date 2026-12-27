# Dowse: read this first (`AGENTS.md`)

> **The full project guide is in another folder:** `~/Developer/local-mac-brain-1.1/AGENTS.md` (branch `v1.1`). Read it before any app work. It covers the code map, database, privacy rules, server API, tests, releases, known gaps and plans.
>
> **This folder (`local-mac-brain`, branch `round-2`) is for the website and the prompts.** The app code here is old, and its uncommitted edits belong to the owner. Do not build it, edit it or tidy it.

The part below is copied from the full guide, so the basics are here too. If they differ, trust the full guide.

---

## 0. Start here

### What has shipped

| App | Version | How people get it | State on 2026-12-27 |
| --- | --- | --- | --- |
| Mac | **1.1.1** (build 124), one file for Apple chips and Intel, macOS 15+ | DMG on https://dowse-mac.vercel.app | Live, signed and approved by Apple |
| iPhone | 1.0.0 (build 118), iOS 17+, iPhone only | TestFlight, public link on the website | Live. The build stops working about 2027-03-25, so a newer one is needed before then |
| Android | 1.0.0 (code 1), Android 8+ | APK on the website | Live. Not tried on a real phone by us |

There is no Mac App Store version, no Google Play version and no Homebrew package. The phone apps did not change in 1.1, so they stay at 1.0.0.

### Which folder and branch

All of these are worktrees of one repository, so commits made in one are visible in the others.

| Folder (under `~/Developer`) | Branch | Use it for |
| --- | --- | --- |
| `local-mac-brain-1.1` | `v1.1` | **The current app code.** Start new app work from here |
| `local-mac-brain-new-look` | `v1` | The 1.0.0 code (`16da663`). Only for fixes to 1.0, which are then brought into `v1.1` |
| `local-mac-brain` | `round-2` | **The website** (`website/`) and the Gemini prompts. Its app code is OLD and has uncommitted edits that belong to the owner. Do not build, edit or tidy that app code |
| `local-mac-brain-icons`, `local-mac-brain-dowse-ui` | `app-icons`, `codex/dowse-native-ui` | Finished or dropped side work. Leave alone |

`~/Desktop/local-mac-brain` is synced by iCloud and breaks git and SwiftPM. Never work there.

GitHub has only `main` and the old `milestone-*` branches. `v1`, `v1.1` and `round-2` exist **only on this Mac** until the owner says to push them. Do not push without being asked.

### Rules for anyone working here

1. **Never open, print, copy or screenshot the owner's real files.** That includes the 1Password Emergency Kit, Aadhar and GSTR PDFs, and signing keys. Names, sizes and HTTP status are fine. Test with made-up files.
2. **Never touch the live setup:** the installed Dowse app, port `7842`, `~/Library/Application Support/Dowse`, the owner's iPhone, or the simulators "iPhone 17-b1" and "iPhone 16 Pro Max". A release build of the Mac app opens the owner's real data, so do not launch it to test. Use another port and a temporary `--support-dir`, `--inbox-dir` and `--db`.
3. **Never enter, ask for or print passwords or keys.** The owner types them.
4. **Never weaken, skip or delete a test to make it pass.**
5. **Commit only what you were asked to, and push, publish, sign or deploy only with the owner's yes.**
6. **Disk space is tight.** Check `df -h /System/Volumes/Data` first and stop below 3 GB free. A universal release needs about 1 GB of build files.
7. **Write for people.** Text in the app, on the website and in messages to the owner uses short, plain words.
8. **Report honestly.** Say what was not tested. "Tested under Rosetta" is not "tested on Intel".

### Who does what

The owner decides and does anything that needs their Apple account. Gemini (through Google Helium) has built most app features from the `HELIUM_PROMPT_*.md` files. Claude Code has written the prompts, checked the work, built the website and done the signing and releases.

---

## Website

- Live at https://dowse-mac.vercel.app, hosted on Vercel. Plain HTML, CSS and JavaScript in `~/Developer/local-mac-brain/website` (branch `round-2`). There is no build step.
- `site.js` starts with `LINKS`. An empty link shows "Coming soon". Do not edit it by hand: `publish.sh` checks that Apple approved a DMG, or that an APK has the real key, before it copies the file and sets the link.
- `vercel.json` sets a strict content policy, so nothing can load from another site.
- After every deploy, download the file from the live site and compare its SHA-256 with the original.
- "Check for Updates…" in the Mac app opens this address, so it must keep working.

---

## Prompts in this folder

| File | State |
| --- | --- |
| `HELIUM_PROMPT_8.md` | Dowse 1.1, Intel Macs. **Done and released.** Do not run it again |
| `TABLETS_LATER.md` | iPad and Android tablets. Saved for later, not scheduled |
| `HELIUM_PROMPT_5.md` to `HELIUM_PROMPT_7.md` | Done. History only |
