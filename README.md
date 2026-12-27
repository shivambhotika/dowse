<p align="center"><img src="website/img/share.png" alt="Dowse" width="720"></p>

# Dowse

Find anything on your Mac by what is inside it. Ask a question and see the page the answer came from. Everything stays on your own devices.

Dowse is a free, open-source app for Mac, with companion apps for iPhone and Android. There is no account, no cloud and no tracking.

**[Download Dowse](https://dowse-mac.vercel.app)** · [What changed](CHANGELOG.md) · [Privacy](PRIVACY.md) · [Report a problem](https://github.com/shivambhotika/dowse/issues)

| App | Version | Needs |
| --- | --- | --- |
| Mac | 1.1.1 | macOS 15 or later, on an Apple chip or Intel |
| iPhone | 1.0.0 | iOS 17 or later, through TestFlight |
| Android | 1.0.0 | Android 8 or later |

## What it does

- **Search** by the words inside papers, notes, pictures and scans, not only by file name. Press `Option Space` from anywhere.
- **Ask** a question in plain words. Every answer shows the file and page it came from. If your files don't hold the answer, Dowse says so.
- **Coming Up** shows dates found in your papers, such as when insurance ends or a bill is due.
- **Clean Up** finds duplicates, old installers and old screenshots. Files only ever go to the Trash.
- **Do** simple file jobs by typing them. You see what will happen first, and you can undo it.
- **On your phone,** search your Mac over your own Wi-Fi, and keep important papers in a locked Vault that opens offline.
- **For AI apps,** an optional read-only helper (`dowse-mcp`) lets tools on your Mac search your files. Private papers stay hidden from it unless you allow them.

On Intel Macs, and on macOS before 26, answers quote your files directly, because Apple's on-device AI is not available there.

## What it can connect to

Dowse blocks all network use unless you ask for something that needs it, and Settings lists every connection.

- **huggingface.co**, only if you download the optional search model.
- **A web page's own site**, only if you ask Dowse to save that page.
- **Your phone**, only after you connect it with a code. The connection is encrypted and direct.

"Check for Updates" opens the Dowse website in your browser. [PRIVACY.md](PRIVACY.md) has the full list.

## Build, test, and run

> **Tip:** Keep the repo outside iCloud-synced `Desktop`/`Documents` so SwiftPM and `git` aren't slowed down by iCloud Drive locks.

```sh
SCRATCH=$HOME/.cache/dowse-build

# Mac build & full test suite (run alone for accurate timing gates)
swift build --scratch-path "$SCRATCH"
swift test --scratch-path "$SCRATCH"

# Timing gates in isolation
swift test --scratch-path "$SCRATCH" --filter "HybridSearchTests|FileIdentityTests"

# iOS unsigned Simulator build
cd Companion/iOS && xcodegen generate && \
  xcodebuild -project DowseMobile.xcodeproj -scheme DowseMobile \
  -destination 'generic/platform=iOS Simulator' CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=NO build

# Android unit tests & debug APK
cd Companion/Android && \
  JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home \
  ANDROID_HOME=$HOME/Library/Android/sdk \
  ./gradlew --no-daemon testDebugUnitTest assembleDebug
```

## Status

Tested with 262 automatic tests. Intel Macs have been tested only by imitating the chip on an Apple chip Mac, not on a real one: [Docs/INTEL_TEST.md](Docs/INTEL_TEST.md) is a checklist if you have one and would like to help. iPad and Android tablets are not supported yet.

## Documents

| Document | What is in it |
| --- | --- |
| [CONTRIBUTING.md](CONTRIBUTING.md) | How to report a problem or send a change |
| [AGENTS.md](AGENTS.md) | The full project guide: code map, rules, tests, releases and known gaps |
| [Companion/README.md](Companion/README.md) | The phone apps and the server they talk to |
| [Docs/DESIGN.md](Docs/DESIGN.md) | How Dowse should look and move |
| [SECURITY.md](SECURITY.md) | How to report a security problem |
| [Docs/history](Docs/history) | Old plans, reports and prompts, kept for reference |

## License

Dowse is under the [MIT License](LICENSE). It includes other people's open-source code, listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
