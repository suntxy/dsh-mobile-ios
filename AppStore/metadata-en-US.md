# App Store Metadata · English (en-US)

> App: `dsh mobile terminal` / Bundle ID `com.adriansunny.dshmobile`; current submission version **0.4.27** (build **43**, DSH-copy + first-run guide/saved-pairings revision; live App Store version 0.4.23 (31)).
> 2027-01-03 further revision: first-run guide now lists 3 steps (install the dsh-mobile-gateway plugin first, then generate a pairing code); paired Macs are remembered in the Keychain with one-tap reconnect; app icon/main UI unchanged.
> 2027-01-01 re-revision: positioned accurately as the **DSH phone remote**; DSH-only naming, no DeepSeek keyword anywhere; the app icon and in-app UI are restored to the previous version.

| Field | Value | Length |
|---|---|---|
| App Name | dsh mobile terminal | 19/30 |
| Subtitle | DSH phone remote for Mac | 24/30 |
| Promotional Text | One-time purchase. No subscription or ads. DSH phone remote: DSH sessions, approvals, schedules and workspace files on iPhone and iPad. Requires DSH Desktop on a Mac. | 166/170 |
| Keywords | DSH,phone,remote,terminal,workspace,sessions,files,code,agent,AI,schedules,notifications,mac,shell | 98/100 |
| Support URL | https://github.com/suntxy/dsh-mobile-ios/blob/main/SUPPORT.md | — |
| Privacy Policy URL | https://github.com/suntxy/dsh-mobile-ios/blob/main/PRIVACY.md | — |
| Marketing URL (optional) | https://github.com/suntxy/dsh-mobile-ios | — |
| Copyright | 2026 Yuan Sun | — |
| Primary Category | Developer Tools | — |
| Secondary Category | Productivity | — |
| Age Rating | Per App Store Connect questionnaire (expected 4+; see age-rating-plan.md) | — |
| Price | Paid app (one-time purchase): base storefront China mainland **CNY 8.00**; available worldwide with Apple's auto-equalized prices | — |
| In-App Purchases | None (no subscriptions, no IAP, no ads) | — |

## Description

```text
dsh mobile is the phone remote for DSH: from your iPhone or iPad, view and drive the DSH sessions and workspace on your Mac.

Follow your Mac's agent from the couch, on your commute, or while away: keep up with progress, handle approvals and questions, and open generated reports, charts, and code.

REAL-TIME SESSIONS & FULL MARKDOWN
• Live sync with DSH Desktop on your Mac over WebSocket, with automatic reconnection
• Rich answers: headings, lists, quotes, syntax highlighting, tables, and task lists
• Tap local file links, inline images, and inline-code file mentions directly inside answers
• Whole-turn history pagination for long sessions

PROCESS, APPROVALS & QUESTIONS
• Compact process strip with key steps, tool calls, and duration; expand for full details
• Tool approvals and plan review: Allow Once / Allow for Session / Deny, or send feedback
• Interactive ask_user_question cards: single-select, multi-select, notes, and skip
• Per-session permission presets and model switching

SCHEDULES & NOTIFICATIONS
• View, create, edit, pause, resume, and delete scheduled tasks
• Supports daily / weekly / every / cron / at / after rules
• Local notifications for task completion, approvals, questions, and schedules; approve or deny from the lock screen
• Delivery history that jumps back to the session where the task ran

WORKSPACE FILES & ARTIFACTS
• Workspace file tree, result files, and per-turn diffs
• Syntax-highlighted code, Markdown, CSV, images, PDF, HTML, audio, and video previews
• Open, copy, or share generated charts, reports, and tables
• Tap local file links and inline images in answers to view them in the app

CONNECTION & PRIVACY
• Automatic discovery on the same Wi‑Fi (Bonjour), or remote access over a Tailscale encrypted tunnel
• QR pairing; the device token is stored in the system Keychain
• Remembers each paired Mac: after the network recovers or the app returns to the pairing page, reconnect in one tap without pairing again
• No developer-operated server: sessions and files travel only between your Mac and your iPhone/iPad
• Simplified Chinese / English, light / dark themes, adaptive iPhone and iPad layouts

BEFORE YOU START
• Install and run DSH Desktop on your Mac
• In DSH, open Settings → Plugins → Install and add the dsh-mobile-gateway gateway plugin (not included in DSH by default), then restart DSH
• In DSH, open Settings → Phone Connection → Generate pairing code
• Requires iOS 17.0 or later

dsh mobile is an independently developed third-party client, not affiliated with or endorsed by the DSH project.
```

## What's New

```text
What's new in 0.4.27:

• Redesigned first-run guide: first install the dsh-mobile-gateway plugin in DSH on your Mac, then generate a pairing code in Settings → Phone Connection
• New "Saved Macs": paired Macs are remembered; when the network is back, tap to reconnect without pairing again
• Conversation images now open straight into full-screen preview, with pinch-to-zoom, double-tap zoom, drag-to-pan and Share
• Back from a file opened in a conversation now returns straight to that session
• iPad now uses a persistent, resizable sidebar for sessions, schedules and settings
• iPad layouts now use the full width in portrait and landscape
• Various bug fixes and polish
```
