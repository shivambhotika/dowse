# Dowse Companion (Server, iOS & Android)

Live local-first companion apps connecting **iPhone** and **Android** directly to your Mac's `dowse-server` over **pinned HTTPS** on Wi-Fi or Tailscale. Zero cloud, zero accounts, zero telemetry.

## Architecture & Security

- **Server (`DowseServer/` — `dowse-server`):** Standalone `Network.framework` HTTPS server with a persistent self-signed RSA-2048 certificate (`0600` permissions, imported memory-only via `kSecImportToMemoryOnly`). Advertises only an opaque `serverID` via Bonjour `_dowse._tcp`.
- **Pairing (`CompanionCore/PairingLink`):** `dowse://pair?v=1&id=...&name=...&u=...&s=...&fp=...` — single-use 5-minute code with 5-attempt lockout, SHA-256 certificate pinning, and hashed Bearer sessions stored with `0600` permissions.
- **iOS (`Companion/iOS/DowseMobile/`):** Native SwiftUI app (`com.dowsemac.mobile`, shares `../../DesignSystem/Shared` for `DowseGlass`, `DowseMotion`, and `GlassFolder`).
  - **Home:** Gold Next-Due hero card + up to 3 following dates (`comingUp` cap `4`), Collections, recent Mac files.
  - **Search:** Live debounced search, `iCloud` badges, Save to Vault, Share.
  - **Ask:** Grounded citation-backed answers using `fileID` on sources + tappable closest files.
  - **Vault (`EssentialsVault.swift`):** Face ID / Touch ID / passcode lock (`LocalAuthentication`), `FileProtectionType.completeUnlessOpen` offline cache, saves **only** user-selected files.
  - **Pairing:** QR scanner (`DataScanner`/`AVFoundation`) + two-step manual fingerprint confirmation, using `sensoryFeedback`.
  - **Legacy cleanup:** Unused demo files `DowseCompanion.swift` and `CompanionTools.swift` were removed in `9dfe62b`.
- **Android (`Companion/Android/`):** Jetpack Compose Material 3 app (`com.dowsemac.companion`).
  - **Security:** Pinned HTTPS `SSLContext`, Android Keystore-backed token store, encrypted `VaultStore` (`AES-256`), `FileProvider` restricted to `cacheDir/shared_files`.
  - **Screens:** `HomeScreen`, `SearchScreen`, `AskScreen`, `VaultScreen`, `PairingScreen`, `QrScannerScreen` (CameraX + ZXing on-device, no ML Kit), `SettingsScreen`.
  - **Release optimization:** R8 (`isMinifyEnabled = true`), resource shrinking (`isShrinkResources = true`), and `proguard-rules.pro` enabled for release builds. Vector launcher icons and `Art*` drawables replace the old `dowse_mark.png`.
  - **Shared v1 helpers:** `DowseMotion.kt` and `GlassFolder.kt`.

## Key `dowse-server` Endpoints

| Endpoint | Auth | Notes |
|---|---|---|
| `GET /api/health` | None | Server status, host, `files`, `semanticBackend`, `fingerprintShort` |
| `POST /api/pair` | Code | Exchanges single-use 6-digit code for Bearer token |
| `GET /api/search?q=&kind=&after=&before=&folder=&offset=&limit=` | Bearer | Routes through `UnifiedSearch` / `browseLibrary`; returns `hasMore` + `results` (`400` if `folder` outside watched roots) |
| `GET /api/filters/folders` | Bearer | Custom folders + watched folders with file counts |
| `GET /api/folders` | Bearer | Ordered smart + custom folders (`Important papers`, `Receipts`, user folders, `Screenshots`, `PDFs`, `Last 7 days`, `Code`) with `dueNote`, `isPrivate`, and up to 3 `paperIDs` (`[]` for private) |
| `GET /api/folders/items?id=&offset=&limit=` | Bearer | Folder contents via `UnifiedSearch.browseLibrary` with `hasMore` |
| `GET /api/thumbnail?id=&size=` | Bearer | Cached JPEG ≤320 px; `404` for missing, iCloud-offloaded, or Important papers |
| `GET /api/collections`, `GET /api/collections/items?id=` | Bearer | Backwards-compatible collections (`color`, `icon`, `path`, `ext`, `category`, `byteSize`, `modifiedAt`, `isICloudOffloaded`, `isAvailable`) |
| `POST /api/ask` | Bearer | Grounded Q&A with `fileID` on sources and `closestFileItems` |
| `POST /api/upload?id=&name=` | Bearer | 1 GB limit, free-space check (`507`), `received_items` atomic dedupe, async indexing, `item_received` event |
| `POST /api/capture` | Localhost / Bearer | Saves note/link into configured `inboxDir`, records in `received_items`, emits `item_received`, indexes asynchronously |
| `GET /api/file?id=&inline=&q=` | Bearer | Streams file (`200`) or triggers iCloud download (`202`) |
| `GET /api/file/meta?id=` | Bearer | Returns `{ fileID, category }` |
| `GET /api/essentials`, `GET /api/proactive`, `GET /api/recent`, `POST /api/event` | Bearer | Vault essentials, Inbox triage/radar/`comingUp`, recent files, personal memory logging |

## Build & Test

### iOS (iOS 17+)
```sh
cd Companion/iOS
xcodegen generate
xcodebuild -project DowseMobile.xcodeproj -scheme DowseMobile \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=NO build
```
*(Signing is required on a real device; Keychain tests return `-34018` when run unsigned on simulator.)*

### Android (API 26+, compileSdk 35, JDK 17)
```sh
cd Companion/Android
JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home \
ANDROID_HOME=$HOME/Library/Android/sdk \
./gradlew --no-daemon testDebugUnitTest assembleDebug
```

## Verified Status (`2026-12-25`, branch `v1`)

- **iOS:** `xcodegen` + `xcodebuild` unsigned Simulator **`BUILD SUCCEEDED`**.
- **Android:** `./gradlew testDebugUnitTest` **`BUILD SUCCESSFUL in 12s`** (**17/17** unit tests passed: `DowseApiClientTest`: 9, `VaultAndHomeTest`: 8; zero Kotlin warnings).
- **Pending v1 items:**
  - iOS `DowseShare` extension target + App Group `group.com.dowsemac.companion` + shared Keychain migration + background `URLSession`.
  - Android `ShareActivity` (`SEND` / `SEND_MULTIPLE`) + WorkManager retry queue.
  - Phone-side thumbnail client & cache (32 MB memory / 100 MB disk, clear on Disconnect).
  - Sideways-scrolling filter chips & bottom sheets (`Type`, `Date`, `Folder`).
  - Replacing `material-icons-extended` on Android with the 18 used vector icons.
  - Interactive simulator/emulator screenshot checks against `Docs/design/v1/screens/`.
