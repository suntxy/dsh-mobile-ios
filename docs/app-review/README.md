# App Review demo video

`demo.mp4` is a 43.3-second, silent screen recording (1100×2390 H.264, 3.4 MB) captured on the iPhone simulator against a local demo host with sample data. It shows:

1. Pairing screen (manual host + 6-digit code), including the nearby-Mac / QR options.
2. Home with recent sessions.
3. Opening a generated product weekly report: Markdown answer with an inline chart image, table, and local file links.
4. Tapping a Markdown file link and viewing `weekly_report.md` in the in-app file viewer (rendered Markdown + inline image + table).
5. Returning to the timeline and opening Schedules (active / paused / ended tasks).

The video was recorded with `xcrun simctl io recordVideo` during an automated UI walkthrough; no real user session or personal data is shown. The host name (`Adrian's MacBook Pro`), workspace, files and screenshots are sample data for demonstration. The simulator's device name appears as `Audit iPhone`.

It is referenced from `AppStore/review-notes.md` for App Review. It is not part of the app binary.
