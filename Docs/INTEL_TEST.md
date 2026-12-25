# Intel Mac Test Checklist (15 Minutes)

Run this checklist on a real Intel Mac running **macOS 15** or newer. Rosetta on an Apple Silicon Mac cannot measure real Intel speed, heat, fan noise, or graphics.

Use a small folder of **made-up test files** (for example one PDF, one note, one screenshot, and one short audio clip).

## 1. Install and open (2 min)
- [ ] Open `Dowse-1.1.0.dmg` and drag **Dowse** to **Applications**.
- [ ] Open **Dowse** from Applications.
- [ ] Confirm there is no "Wrong architecture" or Rosetta prompt.
- [ ] Check **Activity Monitor → Kind**: **Dowse** (and `dowse-server` / `dowse-mcp` if running) should say **Intel**.

## 2. Setup and search (3 min)
- [ ] Add your test folder and wait for reading to finish.
- [ ] Press **Option+Space** to open the command bar.
- [ ] Search for a word inside your PDF and press **Space** to preview it. Confirm the right page opens and the matching line is marked.
- [ ] Confirm scrolling the Library and main window feels smooth without visual glitches or blank panels.

## 3. Ask and Settings wording (2 min)
- [ ] Type `?` and ask a question about your test PDF. Confirm Dowse answers by quoting the exact sentence with a source number.
- [ ] Open **Settings → AI & Models**.
- [ ] Confirm it says: **"Not available on Intel Macs. Dowse answers by quoting your files."**
- [ ] Confirm it does **not** tell you to turn on Apple Intelligence in System Settings or update to macOS 26.

## 4. Audio file (2 min)
- [ ] Put a short `.m4a` or `.mp3` file in the test folder.
- [ ] Confirm Dowse stays responsive, keeps the file searchable by **name**, and never sends audio over the network (check **Settings → Network**).

## 5. Phone connection (3 min)
- [ ] Open **Settings → Phone** and pair an iPhone or Android phone on the same Wi-Fi.
- [ ] Search for your test PDF from the phone and open it.
- [ ] Ask a question from the phone and confirm the quoted answer and source appear.

## 6. Clean up / AI tools privacy (2 min)
- [ ] Put a fake note with `password: FakeValue1234` in the test folder.
- [ ] If you use an MCP tool, confirm it cannot see the note and that Dowse hides `FakeValue1234`.
- [ ] Move one test file to Trash via Clean Up, then click **Undo** in History and confirm it comes back.

## 7. Idle check (1 min)
- [ ] Leave Dowse open and idle for 1 minute.
- [ ] Check **Activity Monitor**: CPU should stay near 0% and fans should stay quiet.

## What to report back
1. Mac model, chip, RAM, and macOS version.
2. Any step above that failed or looked wrong (with a screenshot if visual).
3. Approximate time for the first search after opening Dowse.
