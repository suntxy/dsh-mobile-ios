<p align="center">
  <img src="docs/screenshots/05-app-icon.png" width="128" alt="dsh mobile app icon">
</p>

<h1 align="center">dsh mobile</h1>

<p align="center">
  Unofficial iOS client for DeepSeek Harness (dsh) — view and drive your dsh sessions and workspace on your Mac from iPhone / iPad.
</p>

<p align="center">
  <a href="README.md">简体中文</a> · <b>English</b>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/iOS-17.0%2B-blue" alt="iOS 17.0+">
  <img src="https://img.shields.io/badge/Swift-5.0-orange" alt="Swift 5.0">
  <img src="https://img.shields.io/badge/license-MIT-green" alt="MIT">
  <img src="https://img.shields.io/badge/version-0.4.19%20(20)-lightgrey" alt="0.4.19 (20)">
</p>

---

## Overview

**dsh mobile** is a native SwiftUI iOS client that connects to [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) (`dsh`) running on your Mac.

It does not talk to dsh directly; instead, a companion gateway plugin (`dsh-mobile-gateway`, maintained separately and not included in this repository) exposes sessions, tool-call approvals, workspace files and results over HTTP / WebSocket to your phone:

- **Same Wi‑Fi LAN**: automatic discovery via Bonjour / mDNS (`_dsh-mobile._tcp.local`), plain-text direct connection, no IP typing needed.
- **Remote access**: automatically reuses the port already exposed by Tailscale (`tailscale serve`) — no extra ports to open.
- **Automatic network switching**: seamlessly switches between LAN and Tailscale when you leave or return home, keeping the session alive. The status pill on the home screen and the Settings page show the live state of both links with actionable hints.
- **Pairing**: scan the QR code on the desktop "Mobile connection" page (`dshmobile://` URL scheme). The device token is stored in the system Keychain.

> ⚠️ This is an unofficial community client and is not affiliated with DeepSeek. Current version `0.4.19 (20)`, in beta.

## Features

### Sessions & interaction
- Opens straight into the most recent session; bottom banner switches between Sessions / Schedules / Settings
- Top-left groups button mirrors dsh's workspace browser: each workspace lists its sessions from its authoritative `sessionIds` ledger, and every independent session outside all workspaces goes into one “Ungrouped” bucket at the end (never split into fake workspaces by cwd); membership changes sync live over WebSocket; tap a session to open it
- **Compact intermediate process** over WebSocket: the main transcript foregrounds your input and the model's final answer. Each turn's work settles into one quiet tertiary line with status and elapsed time, followed by at most three dsh activity summaries ("Ran commands", "Modified files", "Retried model request" — ranked by distinct call count). Tapping the status line or any key step opens a small bottom sheet with that turn's process details: thinking is a single-line preview until expanded, tool rows reuse the existing detail card, and interim replies, retry delays/failure reasons and full outputs stay on demand. Chain-of-thought, stage replies and tool cards no longer take over the transcript, and normal completed turns no longer add a "Turn N complete" rule
- **Full-width model answers**: the final answer is plain Markdown spanning the full transcript width with the same left edge as the compact process strip; the old avatar/sparkles gutter and its left indentation are gone, so paragraphs, lists, quotes and code blocks no longer sit shifted to the right
- **Full Markdown rendering**: adds GitHub-style **tables** (column-aligned, horizontally scrollable, inline Markdown in cells) and **task lists** (`- [x]` check state + strikethrough); tables, task items, `~~~` fences and `1)` ordered lists no longer appear as raw Markdown syntax
- **Attachments & voice input**: new paperclip and microphone in the composer. Pick photos (auto-resized to 1600px JPEG, HEIC-safe) or Files (≤6 MB each, up to 8 files, ≤20 MB total); pending attachments appear as removable chips and send with the message — images travel as native image content blocks, files go through the host `fileUploads` receipt flow, and the user bubble keeps `📎 image/file: name`. Voice dictation uses Apple's on-device Speech framework and drops editable text into the composer (microphone/speech permissions requested on first use)
- **Interactive `ask_user_question` / plan review**: when the agent asks a question or submits a plan, a card appears above the composer (single/multi-select, free-text note, Markdown plan preview); the host turn resumes only after the answer is submitted and the answer joins the same turn's transcript. In plan review, `Approve` approves; a written note asks for plan changes instead of approving. With no phone online the desktop answerer takes over
- **Local notifications & lock-screen approvals**: background approval requests, questions and normal completion of the current turn raise a local notification/sound; approval notifications carry "Approve once / Allow for this session / Deny" actions that can be handled straight from the notification (device unlock required), and tapping opens the session. Works while the app is still alive in the background with its WebSocket; true wake-up after suspension needs an APNs relay
- **Notification settings**: a new "Notifications" entry in Settings opens a page that shows whether the app's notifications are currently on (from the system authorization state). When off, it offers "Turn on notifications" / "Open in system Settings" to request permission or jump to this app's system Settings page; the status refreshes when returning. Users can toggle "Task result notifications", "Task confirmation notifications" and "Scheduled task notifications" independently, all **on by default** and persisted in UserDefaults. Turning a type off only suppresses that local notification; task execution and approval/question cards are unaffected. Scheduled deliveries arrive via the gateway's `scheduled_task` frame (tap opens the target session), with a non-blocking top banner in the foreground
- **Plugin management**: a new "Plugins" entry in Settings (`settings.row.plugins`) opens two groups — "Installed plugins" and "Optional official plugins" — each row showing localized title/description, version, component count, enabled/disabled/download-needed/official badges and a switch. Turning off calls the host's `setBundleEnabled`; on-demand official bundles that need a download ask for confirmation and then install through `installBundle`. The Install button (`plugins.install`) opens a form accepting an npm package (optionally with version), Git address, tarball or host-readable path; it first runs `inspect` (showing package/version/description/bundle declaration or refusal reason), then installs and enables through the host's pnpm. Core/managed bundles and the mobile gateway itself (`dsh-mobile-gateway`) are not toggleable from the phone; all writes need input permission (read-only devices are refused)
- **Schedules Tasks / Results bar**: a capsule switcher at the top of Schedules (`schedules.tab.tasks` / `schedules.tab.results`) defaults to Tasks (existing grouped tasks); Results shows historical deliveries from the gateway's `GET /schedules/results` (aggregated host `schedule.history`, newest first) with task title, recurrence rule, fired time, status (triggered/running), prompt preview and target session. Tapping a result opens the session where that run happened so the full output is visible; pull-to-refresh, no create button on Results, and a result-count badge
- **Global consistency P2 (0.4.19)**: the bottom bar now uses a neutral selected state (darker icon/label + very faint neutral wash, no saturated blue pill; slightly shorter, light haptic on tab switch). Home gets floating white circular groups/settings buttons, a 26pt semibold title, a radius-24 floating composer card with soft focus edge, a borderless search field and borderless 18pt session rows (pins intact); shared `Card` is borderless 18pt, `Pill` and error banners lose their strokes, toasts float. Settings uses a floating nav button, 32pt icon tiles/15pt row titles and calmer spacing; Schedules groups its top actions into a floating pill, uses a neutral floating selected segment, neutral section headers, borderless 18pt task/result cards and un-stroked action buttons; Plugins, Groups drawer, FileViewer tabs and Jobs refresh controls follow the same floating/borderless language. Approvals, questions, errors and live state keep their emphasis.
- **Reading experience redesign (0.4.18 P0+P1 · light by default)**: new installs default to a neutral, low-chroma light theme (`#F8F8F8` canvas, `#FFFFFF` floating surfaces, `#EFEFF1` neutral-gray user bubble, near-black type; accent reserved for send/links/live state/selection). Dark was refined to neutral charcoal (`#0B0C0F` / `#14161A` / `#25282D` bubble); explicit dark/system choices are preserved. Answers use a 16 base size with a clearer H1/H2/H3 hierarchy, ~9 block spacing, 5 paragraph line spacing, hanging list indents and borderless tables/code. Completed process runs collapse to one quiet “Completed, took … ›” row — key steps/tools are in the process sheet — while live/failed/stopped runs keep light key-step chips; result-file and turn-change cards are borderless soft surfaces; approvals/questions/failures stay prominent. The header uses a floating circular groups button, 17pt title and light subtitle, with plus + gear grouped in a floating capsule; back-to-bottom is a 38pt circular button with a pending-count badge; the composer is a floating white radius-24 card with soft shadow, no top divider and a lower-contrast context row; each finished answer has a quiet action row: copy, read aloud (local system TTS, tap again to stop) and share. Global page/nav unification is intentionally deferred to the next phase (P2).
- **Session top-right buttons & pinning**: the first button is now a **plus** (`timeline.newSession`) that closes the current conversation and opens the new-session Home page; the second is a **gear settings** menu (`timeline.sessionSettings`) with: **Runtime environment** (renamed from Session panel, still hosts environment info/background jobs/terminals), **Result files (all artifacts)** (opens the viewer's Results & artifacts tab listing every tool output and artifact file), **Rename**, **Export Markdown**, **Pin session / Unpin session**, and **Archive and return**. New session moved to the plus, Tasks & terminals moved behind the Runtime environment panel, and refresh actions were removed from the menu. Pinning persists through dsh's registry pin set (`POST /sessions/:id/pin`, `Session.pinned`); pinned sessions lead the Home recent list and their workspace group with an orange pin marker (also shown in the timeline title); the Home row menu/context menu can also pin/unpin; archiving clears the pin.
- **Edge swipe navigation**: drag inward from the outer 16 pt on either screen edge without interfering with buttons or horizontal scrolling. Swiping left from the right edge moves to the next main page (Chat → Schedules → Settings); swiping right from the left edge backs out one level at a time — leaving a session returns Home, leaving a Settings sub-page returns to Settings, Schedules Results returns to Tasks, then the previous main tab (full-screen routes such as Jobs/terminals, results and file previews unwind their stack first). Modal sheets keep system swipe-down / Cancel; the keyboard does not intercept edge gestures
- **Expanding composer with bottom toolbar**: tapping the conversation input animates it with a smooth ease-out from a compact single line to about three lines, growing up to nine lines so long drafts stay readable. The command palette, attachment, voice, stop and send buttons now sit in a horizontal toolbar below the field instead of a left column, so multi-line input no longer leaves a blank gutter above the buttons; the field border highlights while focused; the keyboard dismisses automatically when an interactive question card arrives so its options stay visible
- **History paged by whole user turns**: the first load fetches the latest 8 user rounds, each with its question, full process, final answer and end-of-turn changes. Even when a turn contains hundreds of tool events its question stays in the page. Scrolling up and tapping “Load earlier messages” fetches 8 more complete earlier rounds (repeatable back to the start); the button shows progress and disappears after the oldest round loads
- End-of-turn "Changes this turn": reads dsh's `workspace/changes` summary and is **collapsed by default**, showing only the changed-file count and +/- totals; tap to reveal the file rows and line counts, then tap a file for that turn's diff
- Top-bar "Session panel": environment (working directory, workspace, model, permission preset, host) plus background jobs (cancellable) and terminal sessions, refreshing while open
- Only valuable content is shown: harness-injected `user/message` context (`<system-reminder>` time/runtime context, skill catalog, model-switch notices, background job / subagent notices…) never appears in the session window, user-bubble count or exports
- Tool-call approvals: inline "Approve / Allow for this session / Deny" cards; permissions come from and stay live-synced with dsh `permissionPresets`, and approval behaviour follows the host preset
- Model retries stay visible: `llm/retry` / `llm/retry-started` become part of the compact process ("Retried model request ×2"); expanding the row shows delay, failure reason and error code
- Model picker in the composer reads the live dsh model catalog; the choice applies to the next turn and sticks with the session
- Permission preset switching: the top-bar capsule shows dsh's current preset (Read Only / Workspace Write / Full access / Auto review EXP …) and lists the host catalog verbatim. Selecting Full access or Auto review first shows the dsh-style risk acknowledgement; a failed switch keeps the last confirmed preset
- Command palette, worktree / workspace switching
- Background and foreground Jobs list, interrupt / resume, result viewer; Schedules list with run-now / pause / resume / delete

### Workspace & files
- Workspace file tree and read-only viewer for code, text, images, PDF, HTML, audio and video
- **Syntax highlighting**: C-family, Swift, Python, JS/TS, Go, Rust, Java, Kotlin, Ruby, Objective-C, CSS, HTML/XML, JSON, YAML, TOML, SQL, Shell, Lua, Markdown and more — pure Swift, zero third-party dependencies
- **Media playback**: in-app AVKit video/audio player with Range streaming and scrubbing, not limited by preview size caps
- **Large files & images**: download progress and size-limit notices (suggests sharing/saving when a file exceeds the in-app preview limit); fast preview for HTML / PDF / images
- **Share & copy**: copy full text by fetching the complete file; files are written to disk and handed to the system share sheet

### Settings & polish
- Icon-driven, compact Settings page: each option shows an icon plus its current value instead of long explanatory text
- **Conversation & interaction** (new Settings entry aligned with dsh General's session/interaction groups):
  - **Default permission for new sessions**: choose from the host's `permissionPresets.defaultOptions` (same dsh setting; experimental `auto` can never be a default). Only sessions created afterwards change; the current session keeps its preset. Full access still goes through dsh's risk acknowledgement, then a whitelisted `POST /settings/default-permission` writes `permission.defaultPreset` on the host
  - **Default model for new sessions**: choose from the live host catalog; `POST /settings/default-model` calls `agentDefaultModel.saveSelection` on the host. Only new sessions without an explicit model change, and Home / next new sessions pick it up immediately
  - **Send behaviour while busy**: Steer / Queue (aligned with `ui-conversation.busyEnter`). The app keeps its legacy Steer default; choosing Queue updates the composer hint to "Sending will queue" and shows "Queued · Will send after this turn" on send
- Theme: Dark / Light / **Follow System** (matching dsh's theme choices; follows the device appearance live and persists)
- Three font-size steps (Small / Medium / Large, default Medium)
- Language: Follow System / 简体中文 / English
- Live connection pill with latency
- **Leaner session header**: removed the redundant top-right permission capsule (same selector remains in the composer toolbar); the header keeps groups, title/status, session panel and session menu
- **Aurora Whale icon**: drops the terminal window/`>_` motif for an original mint→aqua→periwinkle whale (default, dark and iOS 18 tinted); reproducible generator `tools/make_app_icon.py`
- Accessibility identifiers throughout and an XCUITest acceptance suite covering the main flows

## Screenshots

> Screenshots are captured against the built-in mock gateway (`MOCK` badge indicates demo mode).

| Home · Sessions | Timeline & tool approval |
| :---: | :---: |
| <img src="docs/screenshots/01-home.png" width="280"> | <img src="docs/screenshots/02-timeline.png" width="280"> |
| **Code preview with syntax highlighting** | **Settings · font size / language / link status** |
| <img src="docs/screenshots/03-code-preview.png" width="280"> | <img src="docs/screenshots/04-settings.png" width="280"> |

## Requirements

- iOS 17.0+ (iPhone / iPad)
- Xcode 16 or later (developed and verified on Xcode 27.1)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) 2.46+ (only needed if you edit `project.yml`)
- On the Mac: DeepSeek Harness desktop app + the `dsh-mobile-gateway` plugin (not included here)

## Getting Started

```bash
git clone https://github.com/suntxy/dsh-mobile-ios.git
cd dsh-mobile-ios

# Open the checked-in Xcode project directly
open DshMobile.xcodeproj

# Optional: regenerate the project after editing project.yml
brew install xcodegen
xcodegen generate
```

1. In Xcode select the **DshMobile** target → Signing & Capabilities:
   - Set **Team** to your own Apple Developer team (a free Personal Team works for simulator / device debugging, but cannot upload to TestFlight).
   - If the bundle ID `com.adriansunny.dshmobile` conflicts with your account, change it to your own reverse-DNS identifier (update `PRODUCT_BUNDLE_IDENTIFIER` in `project.yml` and regenerate).
2. Pick a simulator or a device and run.
3. On your Mac, open "Mobile connection" in dsh, generate the QR code, and scan it with the app to pair.

### Command-line build & archive

```bash
# Simulator build
xcodebuild build -project DshMobile.xcodeproj -scheme DshMobile \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro' \
  -derivedDataPath build/DerivedData

# Release archive (TestFlight / App Store Connect needs a paid developer team and a distribution certificate)
xcodebuild archive -project DshMobile.xcodeproj -scheme DshMobile \
  -configuration Release -destination 'generic/platform=iOS' \
  -archivePath build/DshMobile.xcarchive -allowProvisioningUpdates
```

> If a local sandbox blocks the Swift macro plugin (`swift-plugin-server` reports `malformed response`), append `OTHER_SWIFT_FLAGS='$(inherited) -disable-sandbox'` to the command.

## Project Layout

```
.
├── DshMobile.xcodeproj/       # Xcode project (generated by XcodeGen and committed)
├── DshMobile/
│   ├── App/                   # Entry point, theme, shared components, Markdown renderer, settings, English strings
│   ├── Models/                # Session / timeline / file / host models and JSONValue
│   ├── Networking/            # APIClient, StreamClient (WebSocket), LanDiscovery (Bonjour),
│   │                          # FileDownload (streaming / disk download, progress & limits), KeychainStore
│   ├── State/                 # AppState (core state) + AppState+Connection/WebSocket/Sessions/
│   │                          # Pairing/Schedules/Devices (domain extensions), TimelineBuilder
│   ├── Views/                 # Home / Timeline / ResultViewer / FileViewer / MediaPlayer /
│   │                          # SyntaxHighlight / Settings / Pairing / QRScanner / Jobs / ...
│   ├── Assets.xcassets/       # AppIcon (light / dark / tinted), AccentColor, LaunchBackground
│   ├── en.lproj/, zh-Hans.lproj/  # Localized InfoPlist strings
│   ├── PrivacyInfo.xcprivacy  # Privacy manifest (no tracking, no data collection, UserDefaults CA92.1)
│   └── Info.plist
├── DshMobileUITests/          # XCUITest acceptance suite
├── ARCHITECTURE.md            # Architecture: layers, data flow, channels, approvals, testing
├── tools/make_app_icon.py     # Reproducible app icon generator (PIL + numpy)
├── docs/screenshots/          # README screenshots
└── project.yml                # XcodeGen project definition
```

Architecture overview: [ARCHITECTURE.md](ARCHITECTURE.md).

## Connection & Security Notes

- **Pairing & token**: after pairing, the desktop gateway issues a device token which the app stores in the iOS Keychain (`KeychainStore`). REST calls use `Authorization: Bearer`; `GET /files/raw` and the WebSocket handshake follow the existing authentication conventions. Devices can be revoked from the desktop at any time.
- **Plaintext on LAN**: to keep home-LAN setup simple, LAN connections use plain HTTP / WebSocket (`NSAllowsArbitraryLoads`). Use it only on networks you trust; for remote access, Tailscale (WireGuard-encrypted) is recommended.
- **Minimal data**: the app bundles no analytics, ads or third-party SDKs and collects no data. Sessions and files only travel between your iPhone and your own dsh host. See `DshMobile/PrivacyInfo.xcprivacy`.
- **Permissions**: Camera is used only to scan the pairing QR code; Local Network is used only for Bonjour discovery of and connection to your dsh host.

## Testing

`DshMobileTests` contains 29 unit tests covering timeline functions (stage-reply folding, retries and timing, at most three key steps, stale live-stream suppression), dsh title derivation, permission mapping and theme/send preferences. `DshMobileUITests` is an end-to-end XCUITest acceptance suite (17 tests: pairing, sessions, approvals, compact process sheet, session defaults, file preview, syntax highlighting, media playback, download limits, settings persistence, etc.). It expects a mock gateway and launch arguments (`-uitest-*`). The mock gateway lives outside this repository, so to run the full suite after cloning you need to wire up your own gateway or mock.

```bash
xcodebuild test -project DshMobile.xcodeproj -scheme DshMobile \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro'
```

## Roadmap

- [x] LAN Bonjour discovery + Tailscale remote + automatic switching
- [x] File tree and code / image / PDF / HTML / audio-video preview
- [x] Syntax highlighting, streaming media playback, large-file progress and limits
- [x] Three font sizes and Chinese / English switching
- [x] App icons (including dark / tinted), privacy manifest, TestFlight readiness
- [ ] Public TestFlight beta
- [ ] Open-source the companion gateway plugin

## License

Released under the [MIT License](LICENSE).
