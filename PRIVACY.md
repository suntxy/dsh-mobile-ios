# dsh mobile 隐私政策 · Privacy Policy

**生效日期 / Effective date：2026-12-27**
**适用范围 / Scope：dsh mobile iOS 应用（Bundle ID: `com.adriansunny.dshmobile`）及其官方开源仓库**

> 简体中文在前，English below.

## 简体中文

### 1. 概述

dsh mobile 是一个**社区开源、非官方**的 iOS 客户端，用于把你在自己的 Mac 上运行的 DeepSeek Harness（dsh）带到 iPhone 和 iPad。我们不是 DeepSeek 官方，也不运营任何接收你会话、文件或语音的服务器。

**我们的基本原则：不收集你的个人数据，不追踪你，不出售或共享数据，不投放广告，不接入第三方统计或崩溃分析 SDK。**

### 2. 我们不收集的数据

我们（dsh mobile 的开发者）**不会收集、接收、存储或访问**：

- 你的 Apple 账户、姓名、邮箱、电话号码或通讯录；
- 设备广告标识符（IDFA）、用于追踪的标识符或位置信息；
- 你的会话内容、提示词、模型回答、工具调用、终端输出或工作区文件；
- 你的照片、附件、麦克风录音或转写文本；
- 使用统计、分析事件、崩溃日志或广告数据。

应用没有账号注册或登录系统，也没有自建的云端后端。所有网络请求只发往**你自己配置并配对的 Mac 主机**（局域网地址或你自有的 Tailscale 地址）。

### 3. 仅在你的设备上处理的数据

为了完成配对和提供应用功能，以下信息会保存在你的设备本地（或临时缓存），不会发送给开发者：

| 数据 | 用途 / 存储位置 |
|---|---|
| 主机地址（局域网 IP / Tailscale 域名）、主机与设备名称 | 记住上次配对的主机；保存在本机 `UserDefaults` |
| 设备配对令牌（device token） | 配对后访问你的 Mac 主机；保存在 iOS **钥匙串（Keychain）** |
| 会话列表、会话内容、工具调用、审批与提问 | 从你配对的 Mac 主机通过直连获取，仅在 App 内显示与缓存；不经过开发者服务器 |
| 工作区文件、结果文件、图片、PDF、音视频 | 仅在你点开查看 / 分享时从你的 Mac 主机下载到本机临时目录或内存 |
| 附件（照片 / 文件） | 只有你在输入框主动选择或拍摄后，才会压缩并发送给你配对的 Mac 主机 |
| 语音输入与转写 | 只有你按住 / 点按麦克风时才会启动。设备支持时优先使用 **iOS 端侧离线识别**；不支持时由系统 Speech 框架处理（见第 5 节）。音频与转写仅用于填充输入框 |
| 设置与通知偏好 | 主题、字号、语言、通知开关、已发通知去重记录等，保存在本机 `UserDefaults` |
| 本地通知 | 由你配对的 Mac 主机通过局域网 / Tailscale 推送的事件（任务完成、审批、提问、定时任务）在本机生成本地通知；不经过开发者运营的推送服务器 |

### 4. 权限说明

- **本地网络 / Bonjour**：用于发现并连接同一 Wi‑Fi 下的 dsh 主机，或经 Tailscale 远程连接。不会用于扫描无关设备或上传网络信息。
- **相机**：仅用于扫描桌面端「手机连接」的配对二维码；不会保存照片或上传图像。
- **照片**：通过系统照片选择器选择要发给你的 dsh 会话的附件；只有你选中的照片会被读取并发送到你的 Mac 主机。
- **麦克风与语音识别**：仅在你主动使用语音输入时使用；用于把口述转成输入框文字。
- **通知**：仅用于显示你配置的任务完成、审批、提问和定时任务提醒。

### 5. 第三方与系统服务

我们**不会**向第三方出售、出租或共享你的数据。以下系统能力由 Apple 或你选择的网络服务提供，适用其各自的隐私政策：

- **Apple iOS 系统服务**：钥匙串、照片选择器、通知、后台刷新（BGTaskScheduler）等由 iOS 在本机提供。
- **Apple 语音识别**：当你使用语音输入且设备不支持端侧识别时，系统可能调用 Apple 的语音识别服务；此时音频处理适用 Apple 的隐私政策。我们不会收到或保存音频。
- **Tailscale**（可选）：如果你选择通过 Tailscale 连接 Mac，连接由你自己的 Tailscale 网络提供；相关流量处理适用 Tailscale 的隐私政策。你也可以只使用同一 Wi‑Fi 局域网直连。
- **App Store / TestFlight**：下载、更新与分发由 Apple 提供并受 Apple 隐私政策约束。

### 6. 网络传输与安全

- 应用只会连接你手动输入或扫码配置的 Mac 主机地址。
- 在同一局域网内，应用可能使用 **HTTP** 直连 Mac 上的网关（默认端口 30800）；在不可信网络中请使用 **Tailscale 加密隧道**或你自建的 HTTPS 反向代理。
- 应用不会跳过系统 TLS 校验去连接其他第三方站点；打开外部 HTTP(S) 链接时由系统浏览器处理。
- 配对令牌保存在系统钥匙串，仅在向你的主机请求时随请求发送。

### 7. 数据保留与删除

- 应用数据保存在你的设备本地以及你自己的 Mac 上。开发者没有你的数据副本。
- 你可以在 App 内取消配对 / 重置配对、清除会话或删除应用来移除本机数据。
- 卸载应用会删除应用容器内的本地数据；iOS 可能保留钥匙串条目，建议先在 App 内取消配对以清除令牌。
- 你的 Mac 上的会话与文件由你自己的 DeepSeek Harness 与工作区管理，删除方式以 DSH 桌面端为准。

### 8. 儿童隐私

本应用不面向 13 岁以下儿童，也不会主动收集任何人的个人信息。若你所在地区对数字同意年龄有更高规定，请在监护人同意下使用。

### 9. 国际用户

dsh mobile 不运营跨境服务器，也没有开发者侧的数据库；你的数据只在你自己的设备与你自己配置的 Mac 主机之间传输。使用 Tailscale 时，其网络基础设施可能位于其他国家 / 地区，适用 Tailscale 的政策。

### 10. 政策更新

我们可能随功能变化更新本政策。更新后的版本会发布在本页面，并更新生效日期；重大变化会在仓库发布说明中提示。

### 11. 联系方式

任何隐私问题、数据请求或删除协助，请通过公开仓库的 Issues 联系我们：
<https://github.com/suntxy/dsh-mobile-ios/issues>

---

## English

### 1. Overview

dsh mobile is a **community-built, unofficial** iOS client that brings DeepSeek Harness (dsh), running on your own Mac, to your iPhone and iPad. We are not affiliated with DeepSeek, and we do not operate any server that receives your sessions, files, or voice data.

**Our principle: we do not collect your personal data, do not track you, do not sell or share data, do not show ads, and do not include third-party analytics or crash-reporting SDKs.**

### 2. Data we do not collect

We (the dsh mobile developers) **do not collect, receive, store, or access**:

- your Apple Account, name, email, phone number, or contacts;
- advertising identifiers (IDFA), tracking identifiers, or location data;
- your session contents, prompts, model responses, tool calls, terminal output, or workspace files;
- your photos, attachments, microphone audio, or transcription text;
- usage analytics, analytics events, crash logs, or advertising data.

The app has no account registration or login system and no developer-operated cloud backend. All network requests go only to **the Mac host you configure and pair with** (a local-network address or a Tailscale address that belongs to you).

### 3. Data processed only on your device

To pair with your Mac and provide app features, the following information is stored locally on your device (or in temporary memory/cache) and is not sent to the developer:

| Data | Purpose / storage |
|---|---|
| Host address (LAN IP / Tailscale hostname), host and device names | Remember the last paired host; stored in local `UserDefaults` |
| Device pairing token | Authenticate requests to your Mac; stored in the iOS **Keychain** |
| Session list, transcripts, tool calls, approvals, questions | Fetched directly from your paired Mac and shown/cached inside the app; never through developer servers |
| Workspace files, artifacts, images, PDFs, audio/video | Downloaded from your Mac to local temporary storage or memory only when you open or share them |
| Attachments (photos / files) | Sent to your paired Mac only when you explicitly pick or capture them in the composer |
| Voice input and transcription | Starts only when you tap the microphone. On-device speech recognition is used when supported; otherwise the system Speech framework handles it (see section 5). Audio/transcript is used only to fill the composer |
| Preferences and notification settings | Theme, text size, language, notification toggles, delivered-notification de-duplication records, etc., stored in local `UserDefaults` |
| Local notifications | Events pushed by your paired Mac over LAN/Tailscale (task completion, approvals, questions, scheduled tasks) produce local notifications on your device; no developer-operated push server is involved |

### 4. Permissions

- **Local Network / Bonjour**: discover and connect to a dsh host on the same Wi‑Fi, or connect remotely via Tailscale. It is not used to scan unrelated devices or upload network information.
- **Camera**: scan the pairing QR code from the desktop "Phone access" page only; photos are not saved or uploaded.
- **Photos**: pick attachments through the system photo picker; only the items you select are read and sent to your Mac.
- **Microphone & Speech Recognition**: only when you actively use voice input, to turn dictation into composer text.
- **Notifications**: show the task completion, approval, question, and scheduled-task alerts you enable.

### 5. Third parties and system services

We **do not** sell, rent, or share your data with third parties. The following system capabilities are provided by Apple or by a network you choose, and are governed by their own privacy policies:

- **Apple iOS system services**: Keychain, photo picker, notifications, and background refresh (BGTaskScheduler) run on your device.
- **Apple Speech Recognition**: if you use voice input on a device that does not support on-device recognition, iOS may use Apple's speech recognition service, subject to Apple's privacy policy. We never receive or store your audio.
- **Tailscale** (optional): if you connect to your Mac through Tailscale, the connection is provided by your own Tailscale network and is subject to Tailscale's privacy policy. You can also use direct LAN connections only.
- **App Store / TestFlight**: download, updates, and distribution are provided by Apple under Apple's privacy policy.

### 6. Network transport and security

- The app connects only to the Mac host address you enter or scan.
- On a local network, the app may connect to the gateway on your Mac over **HTTP** (default port 30800). On untrusted networks, use a **Tailscale encrypted tunnel** or your own HTTPS reverse proxy.
- The app does not bypass system TLS validation to connect to other third-party sites; external HTTP(S) links open in the system browser.
- The pairing token is stored in the system Keychain and sent only in requests to your host.

### 7. Retention and deletion

- App data lives locally on your device and on your own Mac. The developer keeps no copy of your data.
- You can unpair/reset pairing, clear sessions, or delete the app to remove local data.
- Uninstalling removes the app container; iOS may retain Keychain items, so unpair inside the app first to clear the token.
- Sessions and files on your Mac are managed by your own DeepSeek Harness and workspace; use DSH desktop to delete them.

### 8. Children's privacy

The app is not directed to children under 13, and we do not knowingly collect personal information from anyone. If your region sets a higher digital consent age, use the app with guardian consent.

### 9. International users

dsh mobile operates no cross-border servers and has no developer-side database; your data travels only between your own device and the Mac host you configure. If you use Tailscale, its network infrastructure may be located in other countries/regions under Tailscale's policy.

### 10. Changes to this policy

We may update this policy as features change. The updated version will be posted on this page with a new effective date; material changes will be noted in the repository release notes.

### 11. Contact

For privacy questions, data requests, or deletion assistance, contact us through the public repository's Issues:
<https://github.com/suntxy/dsh-mobile-ios/issues>
