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
  <a href="https://apps.apple.com/us/app/dsh-mobile-terminal/id6849469830"><b>Download on the App Store · dsh mobile terminal</b></a>
  &nbsp;·&nbsp;
  <a href="https://github.com/suntxy/dsh-mobile-gateway"><b>Companion gateway dsh-mobile-gateway →</b></a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/iOS-17.0%2B-blue" alt="iOS 17.0+">
  <img src="https://img.shields.io/badge/Swift-5.0-orange" alt="Swift 5.0">
  <img src="https://img.shields.io/badge/license-MIT-green" alt="MIT">
  <img src="https://img.shields.io/badge/iOS-0.4.27%20(29)-lightgrey" alt="0.4.27 (29)">
  <a href="https://github.com/suntxy/dsh-mobile-gateway"><img src="https://img.shields.io/badge/gateway-0.4.21-3367d6" alt="gateway 0.4.21"></a>
</p>

---

<a id="connection"></a>
## Quick start: connect & pair

> **Two steps: ① install the gateway plugin in DSH on your Mac → ② pair in the dsh mobile app on iPhone / iPad.**
> Once installed and paired, the app connects automatically: LAN on the same Wi‑Fi, Tailscale when away — no re-pairing needed.
>
> 中文说明：[README.md → 连接配置](README.md#connection)

**What you need**

| Where | Requirement |
|---|---|
| Mac | [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) desktop installed and signed in, Node.js 20+ |
| iPhone / iPad | iOS 17.0+, download **dsh mobile terminal** from the [App Store](https://apps.apple.com/us/app/dsh-mobile-terminal/id6849469830) (if it is not available in your storefront, build from source below) |
| Network | Same Wi‑Fi for first pairing; Tailscale is optional for remote access |

### Step 1 · Install the gateway plugin in DSH on your Mac

The companion [**dsh-mobile-gateway**](https://github.com/suntxy/dsh-mobile-gateway) (currently `0.4.21`) is a DSH plugin running inside the Mac desktop app. **Install and enable it first — the iOS app cannot connect to your Mac without it.**

**Option A · Install from the DSH desktop app (recommended)**

1. Open DSH desktop → **Settings → Plugins → Install**.
2. Enter `https://github.com/suntxy/dsh-mobile-gateway` → install and enable it.
3. Upgrading from an older version? Remove the old `dsh-mobile-gateway` in Plugins first, then install the new one.

**Option B · Command line**

```bash
# remove an older install first (skip on first install)
dsh plugin --profile desktop remove dsh-mobile-gateway
dsh plugin --profile desktop add github:suntxy/dsh-mobile-gateway
```

<details>
<summary>Option C · Build from source / local tgz (optional, click to expand)</summary>

```bash
git clone https://github.com/suntxy/dsh-mobile-gateway.git
cd dsh-mobile-gateway
npm ci
npm test          # 98 gateway tests (optional)
npm pack          # -> dsh-mobile-gateway-0.4.21.tgz

dsh plugin --profile desktop remove dsh-mobile-gateway   # when upgrading from an older version
dsh plugin --profile desktop add ./dsh-mobile-gateway-0.4.21.tgz
```

You can also use DSH desktop **Settings → Plugins → Local install** and choose the tgz or directory.

</details>

**Confirm the install (required)**

1. **Quit and reopen DeepSeek Harness** completely so the plugin takes effect.
2. In Terminal, confirm the gateway is running (a listening port and a health-check JSON response):

```bash
lsof -nP -iTCP:30800 -sTCP:LISTEN
curl -s http://127.0.0.1:30800/mobile-api/v1/health
```

3. **Settings → Phone access** should now appear in DSH:
   - No "Phone access" page? Check the plugin is enabled, restart DSH, and confirm in the DSH plugin page / logs that `dsh-mobile-gateway` started.
   - Requirements: DSH `>=0.3.0-rc.3, <0.4.0`, Node.js 20+.

### Step 2 · Pair in the dsh mobile app

1. On your Mac, open DSH **Settings → Phone access** → **Generate pairing code**. The desktop shows a QR code, a 6-digit pairing code and available addresses; the code is **single-use and valid for 5 minutes** — generate a new one if it expires.
2. On iPhone / iPad, open **dsh mobile**. The pairing screen appears on first launch while unpaired.
3. Choose one method, then tap **Connect & Pair**:
   - **Scan QR code (recommended)**: tap **Scan to pair** → allow Camera → aim at the desktop QR code.
   - **Nearby Macs**: on the same Wi‑Fi, tap this Mac in the **Nearby Macs** list (the LAN address is filled and tested automatically).
   - **Manual / pairing link**: tap **Paste pairing link** (use **Copy pairing link** on desktop first), or enter the host address (e.g. `http://192.168.x.x:30800`) and the 6-digit code.
4. After pairing, the app opens Home and connects live. The device token is stored only in the iOS Keychain — you never need to pair again.

**After pairing (optional)**: desktop DSH **Settings → Phone access → Paired devices** lets you allow/deny input, approvals, file & results access, and terminal / jobs access per device. You can also enable **Read-only mode** or revoke the device at any time.

### Connection paths (usually automatic)

- **Same Wi‑Fi**: automatic LAN direct (Bonjour / mDNS discovers `_dsh-mobile._tcp.local`, no IP typing needed). LAN traffic is plain HTTP — use trusted Wi‑Fi only.
- **Remote access (optional)**: install Tailscale on both the Mac and the phone, sign in to the same tailnet, and make sure the Mac already exposes an HTTPS port via `tailscale serve`. The plugin reuses that port at `/dsh-mobile`; returning to the same Wi‑Fi switches back automatically — **no re-pairing**.
- Gateway options (`lanEnabled`, `autoTailscale`, `servePath`, `publicUrl`, `port`, …): [gateway README → Configuration](https://github.com/suntxy/dsh-mobile-gateway#configuration). Connection status and latency are shown in the app's connection status / Settings.

### Setup & pairing FAQ

- **No Mac in "Nearby Macs"**: make sure the phone and Mac are on the same Wi‑Fi without AP isolation; allow **Local Network** for dsh mobile in iOS Settings; confirm LAN direct is enabled in desktop Phone access; or use QR / manual address.
- **QR scanner doesn't react / no camera**: allow **Camera** for dsh mobile in iOS Settings. Simulators have no camera — use **Paste pairing link** or the host address + 6-digit code.
- **Pairing code invalid / expired**: codes are single-use and expire after 5 minutes; generate a fresh one on desktop. If the token is invalid or the device was revoked, unpair in the app and scan again.
- **Can't connect away from the same Wi‑Fi**: both devices must be signed in to the same Tailscale tailnet, and the Mac must expose HTTPS via `tailscale serve`; check the Tailscale channel status in desktop Phone access.
- **Port 30800 is in use**: change `port` in the gateway config and enter the matching address in the app (not usually needed).
- More: [SUPPORT.md](SUPPORT.md) · [GitHub Issues](https://github.com/suntxy/dsh-mobile-ios/issues). Please don't attach device tokens or private file contents.

---

## Overview

**dsh mobile** is a native SwiftUI iOS client that connects to [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) (`dsh`) running on your Mac.

This repository contains the iOS client. Its companion DSH gateway plugin, [**dsh-mobile-gateway**](https://github.com/suntxy/dsh-mobile-gateway), lives in its own open-source repository. The gateway exposes sessions, tool-call approvals, workspace files, results, schedules, plugins and notification events to your phone over a fixed loopback HTTP / WebSocket gateway, and automatically prepares two connection paths:

- **Same Wi‑Fi LAN**: automatic discovery via Bonjour / mDNS (`_dsh-mobile._tcp.local`), plain-text direct connection, no IP typing needed.
- **Remote access**: automatically reuses the port already exposed by Tailscale (`tailscale serve`) — no extra ports to open.
- **Automatic network switching**: hot-switches between LAN and Tailscale when you leave or return home while keeping the session alive. The status pill on Home and the Settings page show both links, latency and actionable hints live.
- **Pairing**: scan the QR code on the desktop "Settings → Phone access" page (`dshmobile://` URL scheme). The device token lives in the system Keychain.

> ⚠️ This is an unofficial community client and is not affiliated with DeepSeek. The App Store listing name is **dsh mobile terminal** ([download on the App Store](https://apps.apple.com/us/app/dsh-mobile-terminal/id6849469830)); `0.4.23 (31)` is live on the App Store, and the current version is `0.4.27` (Xcode Cloud build 41; DSH-only copy revision awaiting review; icon and UI unchanged from the previous version). The companion gateway plugin [dsh-mobile-gateway](https://github.com/suntxy/dsh-mobile-gateway) is `0.4.21`.

## Latest upgrades

- **0.4.27 · First-run guide & saved Macs (build 43 fix)**: the top of the pairing page now walks through 3 clear steps: ① install the `dsh-mobile-gateway` gateway plugin inside DSH on your Mac (DSH has no gateway plugin by default; install it and restart DSH) ② DSH Settings → Phone Connection → Generate pairing code ③ connect from your phone. Pairing records (including tokens) are kept in a Keychain-backed history: after a network failure or a return to pairing, tap a saved Mac under "Saved Macs" to reconnect without pairing again; "Change or add a Mac" on the offline screen no longer wipes saved records; re-pairing the same Mac updates its record.
- **0.4.27 · Conversation images open straight in full screen**: inline images, Markdown image links and image result-file chips now present the Photos-style full-screen viewer immediately — no hop into the workspace file page and a second full-screen transition. Full screen shows a black loading state → image; closing returns to the session in one step. A global `AppState.photoPreview` + RootView `.fullScreenCover` (`PhotoPreviewViewer` downloads/decodes/shows directly) replaces the `FileViewer` route for conversation images. Other files (code, Markdown, etc.) keep the 0.4.26 direct-to-session back behavior; images opened from the file browser still use the viewer inside the file detail page.
- **0.4.26 · Direct back to the session + Photos-style full-screen images**: opening a file from a conversation (Markdown file link, inline-code file mention, result file chip, inline image) now returns straight to that session on back — it no longer stops at the workspace file browser first. Files opened from the file browser still pop back to the list. Images now open in a full-screen, Photos-style viewer covering the whole window (including the iPad sidebar and status bar): aspect-fit the whole image, pinch zoom 1–5×, double-tap 1×↔2.5×, drag to pan when zoomed, tap to hide/show controls; close/back returns to the session in one step, and Share is available in full screen. Images inside the file browser now fit the available width and can be tapped for full screen; tapping an image from a conversation opens full screen automatically.
- **0.4.25 · DSH-desktop-style persistent sidebar on iPad**: the bottom 会话任务 / 定时任务 / 设置 bar is gone on iPad. Those destinations, plus the workspace/session browser, now live in a persistent left sidebar whose glyphs follow DSH: clock for schedules, gear for settings, plus-bubble for New session, panel-left for collapse/expand. The sidebar defaults to 280pt, can be dragged between 264–420pt (width is remembered), and collapses to a 56pt icon rail. Tapping a session only changes the right-hand pane — the sidebar stays fixed open instead of a dismiss-on-tap modal drawer. Includes in-sidebar session search and collapsible workspaces. The content pane still fills the remaining width; Home becomes a clean new-session surface (composer + hint) instead of duplicating the session list. iPhone's bottom bar, groups drawer and layout are unchanged.
- **0.4.24 · Full-width iPad layout**: removes the fixed 820pt / 760pt / 620pt / 560pt centered columns on iPad. Home, Timeline, Schedules, Settings, Result / File viewers, pairing and offline screens now fill the window width using their existing 12–22pt standard horizontal padding; iPhone layout is unchanged. Portrait and landscape reflow immediately. The Schedules Tasks/Results switcher stays at 440pt and leading-aligned instead of stretching, while the 560pt floating dock, groups drawer and overlays keep their design. Updates `test32_ipadAdaptiveLayout` to assert real full-window widths for Home, Timeline, Schedules and Settings in portrait and landscape, adding landscape Timeline / Home checks.
- **0.4.23 · Generated files and images inside answers open in the app**: local Markdown file links (absolute paths wrapped in angle brackets, relative paths, `#L24-L30` / `:24` line suffixes, percent-encoded, Chinese and space-containing paths) now open in the in-app file viewer on tap, reusing syntax highlighting, Markdown, CSV, image, PDF and media previews. Local Markdown images `![chart](<...png>)` render as a thumbnail card with a caption and open the full-screen pinch-zoomable image viewer; inline-code file mentions such as `` `report.md` `` and `` `src/config.js` `` become tappable too (turn-produced file vocabulary plus a conservative path/extension heuristic). HTTP(S) links still go to the system browser, and paths outside the workspace show the viewer's clear error. Also fixes white-on-white file viewer title/toolbar buttons in the light theme; adds 6 parser unit tests and `test33_markdownFileLinksAndImages`.
- **0.4.22 · iPad sizing**: iPhone layout is unchanged; on iPad Home / Timeline / Schedules use a centered **820pt reading column**, Settings **760pt**, pairing 620pt and offline 560pt; ResultViewer / Jobs 900pt and FileViewer 1100pt. The bottom bar becomes a centered **560pt floating dock** instead of stretching across a 13-inch screen; the groups drawer widens to 390pt, and the global question alert / toast are capped at 600pt / 620pt. Portrait, landscape and narrow Split View / Stage Manager windows fall back to full width automatically. Settings shows “This device” with an iPad icon on iPad. Adds the iPad-only UI acceptance test `test32_ipadAdaptiveLayout` (portrait + landscape + drawer width assertions).
- **0.4.21 · Task completion notifications no longer go missing**: fixes “notifications are enabled, but no notification arrives when a task completes”. With **Task result notifications** on, a normal completion in **any session** now produces a local notification (not just the currently subscribed session), including a banner and sound while the app is in the foreground, on another tab or on Home. For every completed turn the gateway records a stable completion notice and broadcasts a global `task_finished` frame (no session subscription required). A persisted dedupe ledger on the phone handles live frames, `snapshot.completions` and `GET /notifications/completions` catch-up so each completion notifies exactly once. Adds opportunistic `BGAppRefresh` catch-up and a short background grace period. **Boundary**: there is still no bundled APNs relay — after iOS fully suspends/kills the app, delivery depends on the system's `BGAppRefresh` timing or the next app open; true remote wake-up requires an Apple APNs key and relay service.
- **0.4.20 · Questions never leave the run stuck (offline reachability / late answers / skip / global alert)**: when the Agent calls `ask_user_question` or asks for plan review, the gateway now keeps the question pending for any paired phone with input permission even while the app is backgrounded or its WebSocket is temporarily offline. Desktop remains a fallback (an online phone gets an 8-second reading grace period; an offline phone hands over to desktop immediately; whichever answers first wins), and the phone recovers the pending card from `snapshot.pendingQuestions` when it reconnects. Timed questions that outlive their foreground wait stay answerable as “Work continued — you can still answer”; late answers are steered through the Host `userQuestions.answer` RPC. `(Recommended)` / `(推荐)` suffixes are display-only and normalized on submit; explicit **Skip this question** (empty answer semantics), optionless free text, and single/multi-select plus custom notes are supported. Pending questions now show “Waiting for answer” on the timeline header, Home active cards, drawer rows and the back-to-bottom pill; when you are outside the waiting session (Home, another tab/session, or a pushed route) a tappable/dismissible top **question alert** takes you straight back to answer.
- **0.4.19 · Global consistency P2**: the bottom bar now uses a neutral selected state (darker icon/label + a very faint neutral wash, no saturated blue capsule, light haptic on tab switch). Home gets floating white circular groups/settings buttons, a 26pt semibold title, a radius-24 floating composer card with soft focus edge, a borderless search field and borderless 18pt session rows. Shared `Card`, `Pill`, Toast and error banners lose their strokes; Settings, Schedules, Plugins, the Groups drawer, FileViewer and Jobs adopt floating white controls and borderless rounded cards. Approvals, questions, errors and live state keep their emphasis.
- **0.4.18 · Reading experience redesign (light by default)**: new installs start in a neutral, low-chroma light theme (`#F8F8F8` canvas, `#FFFFFF` surfaces, `#EFEFF1` user bubble), while dark is refined to neutral charcoal. Answers use a 16pt base with rebuilt H1 / H2 / H3 hierarchy, block spacing, hanging indents and borderless tables/code blocks. Completed process runs collapse to one quiet “Completed, took … ›” row, with details in the process sheet; live/failed/stopped runs keep light key-step chips. The session header uses a floating circular groups button, 17pt title and floating plus/gear capsule; back-to-bottom is a 38pt circle. Completed answers gain **Copy / Read aloud (local TTS, tap again to stop) / Share**.
- **0.4.17 · Header rebuild & pinning**: the top-right corner is now a **plus** (new session) and a **gear** menu containing Runtime environment, Result files (all artifacts), Rename, Export Markdown, Pin / Unpin session and Archive and return. Pinning persists through the host's pin set (`POST /sessions/:id/pin`); pinned sessions lead Home and their workspace group with an orange pin, the timeline title shows it too, and archiving clears the pin.
- **0.4.16 · Edge swipe & expanding composer**: drag in from the outer 16pt of either screen edge to step back or switch Chat → Schedules → Settings without interfering with buttons or horizontal scrolling. Tapping the composer expands it smoothly to about three lines and up to nine; command palette, attachment, voice, stop and send buttons move to a horizontal toolbar below the field. Interactive question cards dismiss the keyboard automatically.
- **Repository update**: the app icon is now **“M Whale · Cobalt Leap”** — the original DSH whale vector (nothing redrawn), turned 10.5° counter-clockwise, recoloured from cobalt to aqua, with a rounded coral **M (Mobile)** badge near the tail; light, dark and iOS 18 tinted appearances are included. The companion `dsh-mobile-gateway` source now lives in its own repository, [**suntxy/dsh-mobile-gateway**](https://github.com/suntxy/dsh-mobile-gateway), open-sourced under the MIT License and maintained separately from the client.

> Earlier 0.4.13–0.4.15 releases introduced GitHub-style Markdown tables / task lists, photo and file attachments, voice input, interactive `ask_user_question` / plan review, local notifications and lock-screen approvals, notification preferences, plugin management and schedule history. See the feature list below.

## Features

### Sessions & interaction

- Opens straight into the most recent session; bottom navigation switches Sessions / Schedules / Settings. WebSocket streaming updates the transcript live, with automatic reconnect and channel failover
- **Workspace & session grouping**: the top-left groups button mirrors dsh's workspace browser — members come from the authoritative `sessionIds` ledger and every independent session goes into one “Ungrouped” bucket at the end (never guessed from cwd). Membership changes sync live over WebSocket; pinned sessions sort first in Home and their group with a pin marker
- **Compact intermediate process**: the transcript foregrounds your message and the final answer. Each turn's work collapses into one quiet status + elapsed-time line with at most three activity summaries (“Ran commands”, “Modified files”, “Retried model request”). Open the process sheet for thinking previews, full tool cards, interim replies, command output and retry details (delay, reason, error code). Normal completed turns no longer add a “Turn N complete” divider
- **Full-width answers & full Markdown**: answers span the full transcript width and render headings, lists, quotes, code blocks, emphasis, links, strikethrough, GitHub-style **tables** (column alignment, horizontal scroll, inline Markdown in cells), **task lists** (`- [x]` state + strikethrough), `~~~` fences and `1)` ordered lists; since **0.4.23**, local file links, inline local images and inline-code file mentions in answers open directly in the in-app viewer
- **Whole-turn history & turn changes**: the first load brings the latest 8 complete user turns (question, full process, final answer, end-of-turn changes); “Load earlier messages” fetches 8 more each time so questions never get pushed off a page by hundreds of tool events. “Changes this turn” is collapsed by default to file count and +/− totals; expand for file rows and tap for per-file diffs
- **Composer & attachments**: tap to expand up to 9 lines. Photos are resized to 1600px JPEG (HEIC-safe); Files accept ≤6 MB each, up to 8 files / 20 MB total. Images travel as native image content blocks, files go through the host's `fileUploads` receipt flow, and the user bubble keeps the attachment name. Voice input uses Apple's on-device Speech framework and puts editable text into the composer
- **Interactive questions & plan review**: when an agent calls `ask_user_question` or submits a plan, a card above the composer offers single/multi-select, a free-text note, a skip action and a Markdown plan preview. The same turn resumes with your answer in the transcript. In plan review, only `Approve` approves; a note is treated as feedback requesting changes, and skipping is not approval. If the phone is offline the question stays pending in the gateway while desktop can answer as a fallback, and the phone can pick it up later from Home's “Waiting for answer” row or the global alert; timed questions remain answerable after their wait expires. Only when no paired phone has input permission is the request left entirely to desktop
- **Approvals & permission presets**: inline “Allow once / Allow for this session / Deny” cards, with the catalog read live from the host's `permissionPresets` (Read Only / Workspace Write / Full access / Auto review EXP, etc.). Choosing Full access or Auto review requires the same risk acknowledgement as dsh; a failed switch keeps the last confirmed preset
- **Models & commands**: the composer model picker reads the live host catalog and applies the choice to the next turn for that session; command palette, worktree / workspace switching, and Background / foreground Jobs list with cancel and continue
- **Session controls & navigation**: the top-bar plus starts a new session; the gear menu opens Runtime environment, Result files, Rename, Export Markdown, Pin / Unpin and Archive and return. The Runtime environment panel shows working directory, workspace, model, permission preset, host, background jobs and terminals and refreshes while open. Edge swipes move between main pages or step back one level
- Harness-injected context (`<system-reminder>` time/runtime context, skill catalogs, model-switch notices, background job / subagent notices) is filtered out of the transcript, user bubbles and exports

### Schedules, notifications & plugins

- **Schedules**: grouped tasks with Run now / Pause / Resume / Delete; create and edit from the phone with daily / weekly / every / cron / at / after rules and target a new-session-once, new-every-time or specific session; edits use optimistic concurrency
- **Tasks / Results switch**: the capsule at the top of Schedules switches to Results, listing historical deliveries (task title, recurrence rule, fired time, triggered/running status, prompt preview, target session), newest first with pull-to-refresh. Tap a result to open the session where that run happened; Results hides Create, keeps Refresh and shows a result-count badge
- **Task completion notifications (0.4.21)**: with Task result notifications enabled, a normal completion in **any session** raises a local notification — current session, other sessions, Home or another tab — with a banner and sound in the foreground too. Global `task_finished` frames, `snapshot.completions` and `GET /notifications/completions` feed a persisted dedupe ledger so reconnects neither duplicate nor drop a completion. Leaving the app grants a short (~30s) background grace period, then opportunistic `BGAppRefresh` catch-up (iOS decides the wake time)
- **Local notifications & lock-screen approvals**: approvals, questions and scheduled-task notices remain local notifications. Approval notifications carry Approve once / Allow for this session / Deny actions (device unlock required) and tap opens the session; they are immediate only while the app is alive in the background with its WebSocket
- **APNs boundary**: no APNs key/relay is configured. Once iOS fully suspends or kills the app, there is no immediate remote wake-up; `BGAppRefresh` is not guaranteed to be timely. Real remote push requires an APNs relay
- **Notification settings**: shows the live system authorization state with Turn on / Open system Settings actions. Task result, Task confirmation and Scheduled task notifications are independent switches, **on by default**, persisted locally. Scheduled deliveries arrive via the gateway's `scheduled_task` frame and show a non-blocking top banner in the foreground
- **Plugin management**: the Plugins page groups Installed plugins and Optional official plugins, showing localized title/description, version, component count, enabled state and official/download-needed badges. Switches call the host's `setBundleEnabled`; on-demand official plugins confirm before downloading. Install accepts an npm package (optionally versioned), Git URL, tarball or host-readable path, runs `inspect` first, then installs and enables through the host's pnpm. Core/managed bundles and the gateway itself cannot be toggled from the phone; all writes require input permission

### Workspace & files

- Workspace file tree and read-only viewer for code, text, images, PDF, HTML, audio and video; the Results & artifacts page lists every tool output and artifact file
- **Syntax highlighting**: C-family, Swift, Python, JS/TS, Go, Rust, Java, Kotlin, Ruby, Objective-C, CSS, HTML/XML, JSON, YAML, TOML, SQL, Shell, Lua, Markdown and more — pure Swift, zero third-party dependencies
- **Media playback**: in-app AVKit audio/video player with Range streaming and scrubbing, not limited by preview size caps
- **Large files & images**: download progress and limit notices with share/save guidance when a file exceeds preview limits; fast HTML / PDF / image previews
- **Share & copy**: fetch the full text in chunks for copying; write files to disk and hand them to the system share sheet

### Settings & appearance

- **Conversation & interaction defaults** (new Settings entry aligned with dsh General):
  - **Default permission for new sessions**: choose from the host's `permissionPresets.defaultOptions` (experimental `auto` can never be a default). Only new sessions change; the current session keeps its preset. A whitelisted `POST /settings/default-permission` writes the host's `permission.defaultPreset`
  - **Default model for new sessions**: choose from the live host catalog; `POST /settings/default-model` calls `agentDefaultModel.saveSelection` on the host. New sessions without an explicit model follow it immediately
  - **Send behaviour while busy**: Steer / Queue (aligned with `ui-conversation.busyEnter`), with matching composer hints and a “Queued · Will send after this turn” notice
- Theme: **Light (new-install default) / Dark / Follow System**. Dark was refined to neutral charcoal; explicit dark or system choices are preserved
- Three font-size steps (Small / Medium / Large, default Follow System) applied instantly; Language: Follow System / 简体中文 / English; live connection pill with latency
- **New M Whale · Cobalt Leap icon**: uses the original DSH whale vector, rotated 10.5° counter-clockwise, recoloured from cobalt to aqua, with a rounded coral M badge marking Mobile. Light, dark and iOS 18 tinted appearances ship in the asset catalog; vector masters live in `tools/app-icon/` and `tools/make_app_icon.py` reproduces them
- Declarative Privacy Manifest, no analytics, ads or third-party SDKs; accessibility identifiers throughout and an end-to-end XCUITest acceptance suite

## Screenshots

> Captured against the in-repo mock gateway for 0.4.19 (`MOCK` marks demo mode).

| Home · Sessions | Reading surface · compact process & answer actions |
| :---: | :---: |
| <img src="docs/screenshots/01-home.png" width="280"> | <img src="docs/screenshots/02-timeline.png" width="280"> |
| **Schedules · Tasks / Results** | **Groups & sessions** |
| <img src="docs/screenshots/06-schedules.png" width="280"> | <img src="docs/screenshots/03-groups.png" width="280"> |
| **Plugin management** | **Settings** |
| <img src="docs/screenshots/07-plugins.png" width="280"> | <img src="docs/screenshots/04-settings.png" width="280"> |

## Requirements

- iOS 17.0+ (iPhone / iPad)
- Xcode 16 or later (developed and verified on Xcode 27.1)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) 2.46+ (only needed if you edit `project.yml`)
- On the Mac: DeepSeek Harness desktop app + the [`dsh-mobile-gateway`](https://github.com/suntxy/dsh-mobile-gateway) plugin from its standalone repository; testing / packing it from source needs Node.js 20+ and `npm ci`
- Rebuilding the app icon (optional): Python 3, Pillow and a local Chrome / Chromium (`CHROME_BIN` can point to it)

## Build from source (developers)

> App Store / TestFlight users do not need to build; gateway installation and pairing are at the top in [Quick start: connect & pair](#connection).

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
2. Pick a simulator or device and run the app.

> For client work without a real host, clone the standalone gateway repository and run `npm ci && DSH_MOBILE_LAN=0 npm run mock` inside it to start the complete mock gateway on `127.0.0.1:30800`. Gateway installation, pairing and configuration are at the top in [Quick start: connect & pair](#connection).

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

### Rebuild the app icon

```bash
python3 tools/make_app_icon.py --check-only   # validate committed light / dark / tinted PNGs + Contents.json
python3 tools/make_app_icon.py                # render tools/app-icon/*.svg and refresh docs/screenshots/05-app-icon.png
```

The script rasterizes self-contained SVG masters with headless Chrome / Chromium (`CHROME_BIN` overrides the path). Sources are `tools/app-icon/AppIcon-{light,dark,tinted}.svg`; outputs are 1024×1024 RGB PNGs with no alpha (the tinted one is exact neutral grayscale). Committed PNGs are in the repo, so normal app builds do not need this script.

## Project Layout

```
.
├── DshMobile.xcodeproj/         # Xcode project (generated by XcodeGen and committed)
├── DshMobile/
│   ├── App/                     # Entry point, theme, shared components, Markdown, settings, speech, English strings
│   ├── Models/                  # Session / timeline / file / host / plugin / schedule models
│   ├── Networking/              # APIClient, StreamClient (WS), LanDiscovery, FileDownload, KeychainStore
│   ├── State/                   # AppState + Connection / WebSocket / Sessions / Pairing / Schedules / Plugins extensions
│   ├── Views/                   # Home / Timeline / Schedules / Plugins / Settings / FileViewer / MediaPlayer / …
│   ├── Assets.xcassets/         # M Whale AppIcon (light / dark / tinted), AccentColor, LaunchBackground
│   ├── en.lproj/, zh-Hans.lproj/
│   ├── PrivacyInfo.xcprivacy    # No tracking, no data collection, UserDefaults CA92.1
│   └── Info.plist
├── DshMobileTests/              # Swift XCTest unit tests (48)
├── DshMobileUITests/            # XCUITest acceptance suite (33; test32 is iPad-only)
├── tools/app-icon/              # Vector sources for light / dark / tinted AppIcon
├── tools/make_app_icon.py       # SVG → 1024px PNG / rounded preview / validation
├── ARCHITECTURE.md              # Architecture and data flow
├── docs/screenshots/            # README screenshots
└── project.yml                  # XcodeGen project definition
```

More architecture detail: [ARCHITECTURE.md](ARCHITECTURE.md). Gateway source, API and security notes: the standalone [suntxy/dsh-mobile-gateway](https://github.com/suntxy/dsh-mobile-gateway) repository.

## Connection & Security Notes

- **Pairing & token**: after pairing the desktop gateway issues a device token stored in the iOS Keychain (`KeychainStore`). REST uses `Authorization: Bearer`; `GET /files/raw` and the WebSocket follow their respective token conventions. Revoke one or all devices from the desktop at any time
- **Plaintext on LAN**: LAN connections use plain HTTP / WebSocket (`NSAllowsArbitraryLoads`); use only on networks you trust. For remote access, Tailscale (WireGuard-encrypted) is recommended
- **Gateway boundaries**: six-digit pairing codes live five minutes, are single-use and stored only as hashes; device tokens and pairing codes never reach logs; file access is fenced to workspace roots and `~/.dsh/artifacts`; admin routes accept only loopback or the host-origin desktop panel; host settings writes are limited to the `permission.defaultPreset` and `agent-default-model` whitelist
- **Minimal data**: no analytics, ads or third-party SDKs; data travels only between your own iPhone and your dsh host. See `DshMobile/PrivacyInfo.xcprivacy`
- **Permissions**: Camera only scans the pairing QR code; Local Network only discovers and connects to the dsh host; Microphone / Speech only power voice input

## Testing

Current coverage: **48** Swift unit tests (`DshMobileTests`), **33** XCUITest acceptance cases (`DshMobileUITests`; test32 runs on iPad only) and **98** gateway Node tests (the `test/` directory of the standalone `dsh-mobile-gateway` repository).

```bash
# Gateway: clone the standalone repository and run unit / contract / channel tests (no external services)
git clone https://github.com/suntxy/dsh-mobile-gateway.git
cd dsh-mobile-gateway && npm ci && npm test

# Terminal 1: start the UI-test mock gateway on 127.0.0.1:30800
cd dsh-mobile-gateway && DSH_MOBILE_LAN=0 npm run mock

# Terminal 2, from the iOS repo root: run iOS unit + XCUITests (with the mock running)
xcodebuild test -project DshMobile.xcodeproj -scheme DshMobile \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro'
```

`DshMobileTests` covers timeline pure functions, title derivation, permission mapping, preference persistence, grouping and swipe navigation. `DshMobileUITests` uses `-uitest-*` launch arguments against the mock gateway in the gateway repository's `mock/` directory for pairing, sessions, approvals, the compact process sheet, settings and defaults, plugin management, file previews, media playback, edge swipes, expanding composer, pinning, the global-consistency screenshot case and offline questions.

## Roadmap

- [x] LAN Bonjour discovery + Tailscale remote + automatic switching
- [x] File tree and code / image / PDF / HTML / audio-video preview
- [x] Syntax highlighting, streaming media playback, large-file progress and limits
- [x] Three font sizes and Chinese / English switching
- [x] App icon (M Whale · Cobalt Leap, including dark / tinted), privacy manifest, TestFlight readiness
- [x] **Open-source the companion gateway plugin** (standalone repository [`suntxy/dsh-mobile-gateway`](https://github.com/suntxy/dsh-mobile-gateway), MIT)
- [ ] Public TestFlight beta

## Privacy & support

- [Privacy Policy](PRIVACY.md) · [Support & FAQ](SUPPORT.md)
- Public URLs: <https://github.com/suntxy/dsh-mobile-ios/blob/main/PRIVACY.md> · <https://github.com/suntxy/dsh-mobile-ios/blob/main/SUPPORT.md>
- App Store submission materials and review notes: [`AppStore/`](AppStore/README.md)

## License

The iOS client is released under the [MIT License](LICENSE). The companion gateway plugin is open-sourced under the MIT License in its standalone [suntxy/dsh-mobile-gateway](https://github.com/suntxy/dsh-mobile-gateway/blob/main/LICENSE) repository. DeepSeek, DeepSeek Harness and related marks belong to their respective owners; this is an unofficial community client.
