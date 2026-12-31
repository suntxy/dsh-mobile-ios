# App Review Information · 审核备注

> 填入 App Store Connect →「App 审核信息」→「备注」。审核联系人姓名 / 电话 / 邮箱将在登录后从账号资料确认或向用户索取。

```text
App: dsh mobile terminal (com.adriansunny.dshmobile), version 0.4.27 (build 39)

ABOUT THE APP
dsh mobile terminal is an independent, third-party remote client for a Mac-based agent workspace host ("the dsh host"). It is not an AI service, has no user accounts, and does not connect to any developer-operated server. It pairs directly with a Mac running the compatible host software and its open-source gateway plugin `dsh-mobile-gateway` (https://github.com/suntxy/dsh-mobile-gateway).

4.1(a) UPDATE — BRANDING
This revision replaces the app icon with an original design ("Terminal Prompt": a terminal window with a >_ prompt on a warm sand background). The subtitle and all store copy were rewritten in neutral language. The app is an independent client, is not affiliated with or endorsed by any other developer, and does not use third-party logos, names, or trademarks in its icon or metadata.

HOST REQUIREMENT / TESTABILITY
The core workspace features require a Mac running the compatible dsh host software (Node.js 20+) and the gateway plugin. Without a Mac host, the app launches to the complete pairing screen (QR scanner, nearby-Mac discovery, manual host address + 6-digit code); no login or account is required and no personal data is requested. A short demo video is available here:
https://github.com/suntxy/dsh-mobile-ios/blob/main/docs/app-review/demo.mp4

PAIRING / TEST STEPS (about 2 minutes on a Mac)
1. Install the compatible dsh host desktop app (Node.js 20+); setup details are in the gateway README: https://github.com/suntxy/dsh-mobile-gateway
2. Install the gateway: `dsh plugin --profile desktop add github:suntxy/dsh-mobile-gateway`, then restart the host. Verify `curl -s http://127.0.0.1:30800/mobile-api/v1/health`.
3. Open the host's Settings → Phone access and show the pairing QR code (contains a one-time 6-digit code and available addresses).
4. In dsh mobile terminal, scan the QR code, or select a nearby Mac on the same Wi‑Fi / enter the host address and 6-digit code.
5. The app opens Home and the most recent session. No login, account, purchase, or external hardware is needed beyond the Mac running the dsh host and the same Wi‑Fi network.

WHAT REVIEWERS CAN VERIFY
- Pairing screen without a host: QR scanner (camera permission), nearby Mac discovery (Local Network permission), manual pairing fields, and in-app language/appearance settings.
- With a host: live sessions and streaming Markdown; local file links and inline images opening in the in-app viewer; tool approval cards; ask_user_question cards; schedules; workspace file tree, image/PDF/audio/video/code previews; local notifications.

PERMISSIONS
- Local Network / Bonjour: discover and connect to the user's own Mac on the same Wi‑Fi. Remote access optionally uses the user's own Tailscale network (reusing a `tailscale serve` HTTPS endpoint).
- Camera: scans the pairing QR code only.
- Photos: system photo picker for attachments the user chooses to send to their Mac.
- Microphone / Speech Recognition: optional voice dictation into the composer; on-device recognition is requested when supported.
- Notifications: task completion, approvals, questions, and schedule alerts, generated locally from the paired Mac's events.

DATA & PRIVACY
No account. No analytics, advertising, tracking, or developer servers. Session content and files travel directly between the user's Mac and their iPhone/iPad. Privacy Policy: https://github.com/suntxy/dsh-mobile-ios/blob/main/PRIVACY.md

EXPORT COMPLIANCE
The app uses only standard iOS networking (HTTPS/TLS, WebSocket, local HTTP to the user's own host), Keychain, and system frameworks. No proprietary or non-exempt encryption is implemented. `ITSAppUsesNonExemptEncryption` is set to NO in Info.plist.

PURCHASE MODEL
Paid app (one-time purchase); no in-app purchases, no subscriptions, no advertising, and no external purchase links. The App Store handles payment.

SUPPORT
https://github.com/suntxy/dsh-mobile-ios/blob/main/SUPPORT.md
```
