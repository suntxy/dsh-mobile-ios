# dsh mobile 支持 · Support

**App：dsh mobile（iOS 17.0 或更高版本，iPhone 与 iPad）**
**配套主机：Mac 上的 DeepSeek Harness 桌面端 + 开源网关 [`dsh-mobile-gateway`](https://github.com/suntxy/dsh-mobile-gateway)**

> 简体中文在前，English below.

## 快速开始

### 1. 在 Mac 上准备 DSH 与网关

1. 在 Mac 上安装并登录 [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) 桌面端（需要 Node.js 20+）。
2. 安装配套网关插件（任选一种）：
   - 终端：`dsh plugin --profile desktop add github:suntxy/dsh-mobile-gateway`
   - 或在桌面端 **设置 → 插件 → 安装** 填入：`https://github.com/suntxy/dsh-mobile-gateway`
3. 重启 DeepSeek Harness，确认网关已启动：
   ```sh
   lsof -nP -iTCP:30800 -sTCP:LISTEN
   curl -s http://127.0.0.1:30800/mobile-api/v1/health
   ```

### 2. 在 iPhone / iPad 上配对

1. 在 Mac 的 DSH 中打开 **设置 → 手机连接**，生成配对二维码（含 6 位一次性配对码与可用地址）。
2. 打开 dsh mobile，扫描二维码；或手动输入主机地址与 6 位配对码。
3. 同一 Wi‑Fi 下会自动发现「附近的 Mac」，也可在配对页直接选择。
4. 配对成功后，App 将设备令牌保存在系统钥匙串，并进入主页/最近会话。

### 3. 连接方式

- **局域网直连**：手机与 Mac 在同一可信 Wi‑Fi 时自动使用（Bonjour / mDNS 发现）。
- **异地远程**：Mac 与手机都安装并登录同一 Tailscale 网络，且 Mac 上已有 `tailscale serve` 开启的 HTTPS 端口；插件会复用它，离开家时自动切换，无需重新配对。
- 两条通道的状态与延迟可在 App 的连接状态/设置中查看。

## 主要功能

- 会话：最近会话、工作区分组、新建会话、运行中插话/排队、停止回合、切换模型与权限预设
- 实时过程：关键步骤、工具调用、过程小窗、完整 Markdown（表格、任务清单、代码高亮、图片、文件链接）
- 审批与提问：允许一次 / 本次会话允许 / 拒绝、Plan 审查、`ask_user_question` 单选多选与补充说明
- 工作区与结果：文件树、结果与产物、逐文件 diff、图片 / PDF / HTML / 音视频预览与分享
- 附件与语音：相册图片、Files 文件、语音转文字
- 定时任务与通知：查看 / 新建 / 编辑 / 暂停 / 恢复 / 删除；任务完成、审批、提问与定时提醒通知
- 插件与 Jobs：插件启停/安装（需预检）、后台任务与终端会话查看

## 常见问题

### 配对页找不到附近的 Mac？
- 确认手机与 Mac 在同一 Wi‑Fi，路由器未开启 AP 隔离；允许 dsh mobile 使用「本地网络」权限。
- 刷新桌面端「手机连接」页面；或在 App 中手动输入 Mac 的局域网地址（如 `http://192.168.x.x:30800`）与 6 位配对码。
- 确认 Mac 上网关正在监听（见上文 `lsof` 命令）；必要时重启 DeepSeek Harness。

### 配对码无效 / 提示过期？
配对码为一次性且有时效，请在桌面端重新生成后再试。若提示令牌失效，请在 App 内取消配对后重新扫码。

### 离开家后连不上？
检查 Mac 与手机是否登录同一 Tailscale 网络、Mac 上是否已用 `tailscale serve` 暴露 DSH 手机入口；回到同一 Wi‑Fi 会自动切回局域网。

### 收不到通知？
- 在 iOS 系统设置 → 通知 → dsh mobile 中开启通知；在 App 设置中开启「任务结果通知」等开关。
- 当前版本通过本地通知与后台刷新提醒；若 App 被系统完全挂起或杀掉，通知可能延迟到下次唤醒/打开 App（不依赖远程 APNs）。
- 锁屏上的审批/提问操作需要设备解锁，并保持 App 的后台连接存活。

### 无法打开某个文件 / 提示路径不在工作区？
App 只能读取你在 Mac 的 DSH 会话工作区及相关产物目录内的文件；超出范围会按安全策略拒绝。请在桌面端确认文件路径。

### 图片不显示 / 提示图片较大？
较大的图片不会在回答里生成缩略图，点按卡片仍可进入文件查看器；若超过 App 内预览上限，可使用系统分享保存或到 Mac 上查看。

### 如何取消配对 / 清除数据？
在 App 设置或会话菜单中取消配对、重置配对，或直接删除 App。详细信息见[隐私政策](PRIVACY.md)。

### 支持哪些系统？
- iPhone / iPad：iOS 17.0 或更高版本。
- Mac：DeepSeek Harness 桌面端（网关兼容 DSH `>=0.3.0-rc.3, <0.4.0`），Node.js 20+。
- 当前网关版本：`0.4.21`；App 版本：`0.4.23`。

## 反馈与支持

请在 GitHub Issues 提交问题，并尽量附上：
- 设备型号与 iOS 版本
- App 版本、网关版本、DSH 桌面端版本
- 连接方式（局域网 / Tailscale）与复现步骤
- 如有必要可附截图或录屏（请先隐去敏感信息；**不要发送设备令牌或私密文件内容**）

问题反馈：<https://github.com/suntxy/dsh-mobile-ios/issues>

源码仓库：<https://github.com/suntxy/dsh-mobile-ios>
配套网关：<https://github.com/suntxy/dsh-mobile-gateway>

---

## English

### Quick start

1. On your Mac, install and sign in to [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) desktop (Node.js 20+ required).
2. Install the companion gateway: `dsh plugin --profile desktop add github:suntxy/dsh-mobile-gateway`, or use **Settings → Plugins → Install** with `https://github.com/suntxy/dsh-mobile-gateway`. Restart DSH and verify port 30800 is listening.
3. On your iPhone/iPad, open dsh mobile and scan the QR code from DSH **Settings → Phone access**, or enter the host address and 6-digit pairing code manually.
4. Same-Wi‑Fi LAN is used automatically; optional Tailscale lets you connect remotely (reusing your `tailscale serve` HTTPS endpoint). No re-pairing is needed when switching networks.

### Common questions

- **Can't find my Mac on the pairing screen?** Make sure both devices are on the same Wi‑Fi without AP isolation, allow Local Network access for dsh mobile, and confirm the gateway is listening on port 30800. You can always enter the host address and code manually.
- **Pairing code rejected?** Codes are single-use and expire; generate a fresh QR/code from the desktop. If a token is revoked, unpair and pair again.
- **Remote connection fails?** Check both devices are on the same Tailscale tailnet and `tailscale serve` exposes the DSH phone entry on the Mac.
- **No notifications?** Enable iOS notifications for dsh mobile and the relevant toggles in app Settings. Notifications use the background connection and local notifications; if iOS fully suspends the app, delivery may be deferred until the next wake/refresh (no remote APNs relay is configured in this version).
- **File won't open?** Only files inside your session workspace and allowed artifact/attachment roots on the Mac can be read; other paths are refused by the gateway's security policy.
- **Image doesn't load inline?** Very large images show a tappable placeholder that opens the file viewer, where preview limits and Share are available.
- **System requirements:** iOS/iPadOS 17.0+; macOS with DeepSeek Harness desktop; gateway compatible with DSH `>=0.3.0-rc.3, <0.4.0` and Node.js 20+. App 0.4.23, gateway 0.4.21.

### Contact

Open an issue at <https://github.com/suntxy/dsh-mobile-ios/issues> with your device model, iOS version, app/gateway/DSH versions, connection type, and reproduction steps. Do not include your device token or private file contents.

Privacy details: [PRIVACY.md](PRIVACY.md).
