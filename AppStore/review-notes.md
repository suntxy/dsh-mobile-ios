# App Review Information · 审核备注

> 填入 App Store Connect →「App 审核信息」→「备注」。审核联系人姓名 / 电话 / 邮箱将在登录后从账号资料确认或向用户索取。

```text
App: dsh mobile terminal (com.adriansunny.dshmobile), version 0.4.27 (build 43)

ABOUT THE APP
dsh mobile terminal is a phone remote for DSH — the desktop agent workspace host the user runs on their own Mac. It pairs through the companion gateway plugin `dsh-mobile-gateway` (https://github.com/suntxy/dsh-mobile-gateway). It is an independent third-party client, not an AI model or service; it has no user accounts and no developer-operated server.

4.1(a) METADATA UPDATE — DSH COPY
Per the Guideline 4.1(a) feedback, the App Store copy now uses only "DSH" (the name of the desktop host the app controls) and describes the app's actual function: remotely view and control DSH sessions on the user's Mac. The full third-party brand name is not used in the store metadata. The app icon and the main interface remain the design shipped in live version 0.4.23. dsh mobile is an independent DSH companion client, not affiliated with or endorsed by the DSH project.

ONBOARDING & SAVED PAIRINGS
Pairing now opens with a 3-step guide: install the dsh-mobile-gateway plugin in DSH (not included by default); restart DSH → Settings → Phone Connection → Generate pairing code; then connect via Nearby Mac / QR / address + code.
Paired Macs are saved in the Keychain. After a connection failure or a return to pairing, a Saved Macs card reconnects in one tap. Explicit Unpair forgets the active record.

HOST REQUIREMENT / TESTABILITY
Core features require a Mac running DSH Desktop (Node.js 20+) and the gateway plugin. Without a host, the app opens the pairing screen (QR scanner, nearby-Mac discovery, manual host + 6-digit code). No login or account is required and no personal data is requested. Demo video: https://github.com/suntxy/dsh-mobile-ios/blob/main/docs/app-review/demo.mp4

PAIRING / TEST STEPS (about 2 minutes on a Mac)
1. Install and run DSH Desktop on the Mac; setup details: https://github.com/suntxy/dsh-mobile-gateway
2. Install the gateway: `dsh plugin --profile desktop add github:suntxy/dsh-mobile-gateway`, restart DSH, then verify `curl -s http://127.0.0.1:30800/mobile-api/v1/health`.
3. Open DSH's Settings → Phone access and show the pairing QR code.
4. In dsh mobile terminal, scan the QR code (or choose a nearby Mac / enter host + 6-digit code).
5. The app opens Home and the most recent session. No login or purchase is needed.

WHAT REVIEWERS CAN VERIFY
- Without a host: QR scanner (camera permission), nearby-Mac discovery (Local Network), manual pairing fields, language/appearance settings.
- With a host: live sessions and streaming Markdown; local file links and inline images in the in-app viewer; approvals; ask_user_question; schedules; file tree and image/PDF/audio/video/code previews; local notifications.

PERMISSIONS
- Local Network / Bonjour: discover and connect to the user's own Mac on the same Wi‑Fi. Remote access optionally uses the user's own Tailscale network.
- Camera: scans the pairing QR code only.
- Photos: system photo picker for attachments the user chooses to send.
- Microphone / Speech Recognition: optional voice dictation into the composer; on-device recognition is requested when supported.
- Notifications: task completion, approvals, questions, and schedule alerts generated locally from the paired Mac's events.

DATA & PRIVACY
No account, analytics, advertising, tracking, or developer servers. Session content and files travel directly between the user's Mac and their iPhone/iPad. Privacy Policy: https://github.com/suntxy/dsh-mobile-ios/blob/main/PRIVACY.md

EXPORT COMPLIANCE
The app uses only standard iOS networking (HTTPS/TLS, WebSocket, local HTTP to the user's host), Keychain, and system frameworks. No proprietary or non-exempt encryption is implemented. `ITSAppUsesNonExemptEncryption` is set to NO in Info.plist.

PURCHASE MODEL
Paid app (one-time purchase); no in-app purchases, subscriptions, advertising, or external purchase links.

SUPPORT
https://github.com/suntxy/dsh-mobile-ios/blob/main/SUPPORT.md
```
