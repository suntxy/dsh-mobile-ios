<p align="center">
  <img src="docs/screenshots/05-app-icon.png" width="128" alt="dsh mobile app icon">
</p>

<h1 align="center">dsh mobile</h1>

<p align="center">
  非官方 DeepSeek Harness（dsh）iOS 客户端 —— 在 iPhone / iPad 上远程查看并操控 Mac 上的 dsh 会话与工作区。
</p>

<p align="center">
  <b>简体中文</b> · <a href="README_EN.md">English</a>
</p>

<p align="center">
  <a href="https://apps.apple.com/us/app/dsh-mobile-terminal/id6849469830"><b>App Store 下载 · dsh mobile terminal</b></a>
  &nbsp;·&nbsp;
  <a href="https://github.com/suntxy/dsh-mobile-gateway"><b>配套网关插件 dsh-mobile-gateway →</b></a>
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
## 连接配置（先看这里）

> **只需两步：① 在 Mac 的 DSH 上安装网关插件 → ② 在 iPhone / iPad 的 dsh mobile 里扫码配对。**
> 装好插件并配对一次后，App 会自动连接：同一 Wi‑Fi 走局域网，异地自动走 Tailscale，不用重新配对。
>
> English instructions: [README_EN.md → Connect & pair](README_EN.md#connection)

**你需要准备**

| 位置 | 需要什么 |
|---|---|
| Mac | [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) 桌面端（已安装并登录）、Node.js 20+ |
| iPhone / iPad | iOS 17.0+，从 [App Store 下载 dsh mobile terminal](https://apps.apple.com/us/app/dsh-mobile-terminal/id6849469830)（若所在区域未上架，可按[从源码构建](#从源码构建开发者)安装） |
| 网络 | 首次配对建议手机与 Mac 连同一个 Wi‑Fi；异地使用可选装 Tailscale |

### 第 1 步：在 DSH 上安装网关插件

网关 [**dsh-mobile-gateway**](https://github.com/suntxy/dsh-mobile-gateway)（当前 `0.4.21`）是运行在 Mac DSH 内的插件。**必须先安装并启用它，手机 App 才能连上你的 Mac。**

**方式 A · DSH 桌面 App 安装（推荐）**

1. 打开 DSH 桌面端 **设置 → 插件 → 安装**。
2. 填入 GitHub 地址：`https://github.com/suntxy/dsh-mobile-gateway` → 确认安装并启用。
3. 如果装过旧版：先在插件页移除旧的 `dsh-mobile-gateway`，再安装新版。

**方式 B · 命令行安装**

```bash
# 如装过旧版，先移除（首次安装可跳过）
dsh plugin --profile desktop remove dsh-mobile-gateway
dsh plugin --profile desktop add github:suntxy/dsh-mobile-gateway
```

<details>
<summary>方式 C · 从源码 / 本地 tgz 安装（可选，点击展开）</summary>

```bash
git clone https://github.com/suntxy/dsh-mobile-gateway.git
cd dsh-mobile-gateway
npm ci
npm test          # 98 项网关测试（可选）
npm pack          # 生成 dsh-mobile-gateway-0.4.21.tgz

dsh plugin --profile desktop remove dsh-mobile-gateway   # 升级时先移除旧版
dsh plugin --profile desktop add ./dsh-mobile-gateway-0.4.21.tgz
```

也可以在 DSH 桌面端 **设置 → 插件 → 本地安装** 中选择该 tgz 或目录。

</details>

**装完确认（必做）**

1. **完全退出并重新打开 DeepSeek Harness**，让插件生效。
2. 在终端确认网关已经启动（能看到端口监听和健康检查 JSON）：

```bash
lsof -nP -iTCP:30800 -sTCP:LISTEN
curl -s http://127.0.0.1:30800/mobile-api/v1/health
```

3. DSH 的 **设置** 里应出现 **手机连接** 页面，说明插件已加载：
   - 看不到「手机连接」：确认插件已启用、DSH 已重启，并在 DSH 插件页 / 日志确认 `dsh-mobile-gateway` 启动成功。
   - 版本要求：DSH `>=0.3.0-rc.3, <0.4.0`，Node.js 20+。

### 第 2 步：在 App 中配对

1. 在 Mac 上打开 DSH 的 **设置 → 手机连接** → 点 **生成配对码**。桌面端会显示二维码、6 位配对码和可用地址；**配对码 5 分钟内有效、只能使用一次**，过期请重新生成。
2. 在 iPhone / iPad 上打开 **dsh mobile**；首次打开未配对时会进入配对页。
3. 任选一种方式连接，然后点 **连接并配对**：
   - **扫码（推荐）**：点 **扫码配对** → 允许相机权限 → 对准桌面上的二维码。
   - **附近的 Mac**：手机与 Mac 在同一 Wi‑Fi 时，在「附近 Mac」列表点这台 Mac（自动填入局域网地址并测试）。
   - **手动 / 配对链接**：点 **粘贴配对链接**（先点桌面端「复制配对链接」），或手动填主机地址（例如 `http://192.168.x.x:30800`）与 6 位配对码。
4. 配对成功后进入主页并开始实时连接。设备令牌只保存在本机钥匙串，以后不用重复配对。

**配对后（可选）**：在桌面 DSH 的 **设置 → 手机连接 → 已配对设备** 中，可单独设置这台手机是否允许发送指令 / 审批 / 查看文件与结果 / 查看终端与任务，可开启「只读模式」，也可随时吊销设备。

### 连接方式（通常自动切换）

- **同一 Wi‑Fi**：自动局域网直连（Bonjour / mDNS 发现 `_dsh-mobile._tcp.local`，无需填 IP）。局域网是明文 HTTP，请只在可信 Wi‑Fi 使用。
- **异地远程（可选）**：Mac 与手机都安装并登录同一 Tailscale 账号（同一 tailnet），且 Mac 已有由 `tailscale serve` 暴露的 HTTPS 端口。插件会自动复用该端口，把网关挂到 `/dsh-mobile`；回到同一 Wi‑Fi 会自动切回局域网，**无需重新配对**。
- 网关配置项（`lanEnabled`、`autoTailscale`、`servePath`、`publicUrl`、`port` 等）见 [网关 README → 配置](https://github.com/suntxy/dsh-mobile-gateway#配置)；连接状态与延迟可在 App 连接状态 / 设置页查看。

### 安装 / 配对常见问题

- **「附近 Mac」找不到 Mac**：确认手机与 Mac 在同一个 Wi‑Fi、路由器没有开 AP 隔离；在 iOS 设置 → dsh mobile 中允许「本地网络」；确认桌面「手机连接」的局域网直连已开启；或改用扫码 / 手动地址。
- **扫码没反应 / 相机无画面**：在 iOS 设置 → dsh mobile 中允许相机；模拟器没有相机，请用「粘贴配对链接」或手动输入主机地址与 6 位配对码。
- **配对码无效 / 过期**：配对码一次性且 5 分钟过期，在桌面端重新生成后立即使用。若提示令牌失效或设备被吊销，在 App 设置中解除配对后重新扫码。
- **离开同一 Wi‑Fi 就连不上**：确认两端已登录同一 Tailscale tailnet、Mac 已有 `tailscale serve` HTTPS 端口；或查看桌面端「手机连接」的 Tailscale 通道状态。
- **端口 30800 被占用**：在网关配置中修改 `port`，并在 App 手动填写对应地址（一般无需改动）。
- 更多问题见 [SUPPORT.md](SUPPORT.md)，或在 [GitHub Issues](https://github.com/suntxy/dsh-mobile-ios/issues) 反馈（请勿附设备令牌或隐私文件内容）。

---

## 简介

**dsh mobile** 是一个用 SwiftUI 编写的原生 iOS 客户端，用来连接运行在 Mac 上的 [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness)（`dsh`）桌面端。

本仓库包含 iOS 客户端；配套的 DSH 网关插件 [**dsh-mobile-gateway**](https://github.com/suntxy/dsh-mobile-gateway) 在独立仓库开源维护。网关把会话、工具调用审批、工作区文件、结果、定时任务、插件与通知事件通过固定回环 HTTP / WebSocket 暴露给手机，并自动准备两条连接通道：

- **同 Wi‑Fi 局域网**：Bonjour / mDNS 自动发现 `_dsh-mobile._tcp.local`，明文直连，无需手动填 IP；
- **异地远程**：自动复用 Tailscale 已开放端口（`tailscale serve`），不新增端口；
- **网络自动切换**：出门 / 回家时在局域网与 Tailscale 之间自动热切换并保持连接；主页胶囊与设置页实时展示两条链路状态、延迟与操作提示；
- **配对**：扫描桌面端「设置 → 手机连接」里的二维码（`dshmobile://` URL Scheme）即可完成配对，设备令牌保存在系统钥匙串。

> ⚠️ 本项目是社区非官方客户端，与 DeepSeek 官方无关。App Store 上架名称为 **dsh mobile terminal**（[App Store 下载](https://apps.apple.com/us/app/dsh-mobile-terminal/id6849469830)）；已上架版本为 `0.4.23 (31)`，当前版本 `0.4.27`（Xcode Cloud 构建 41，DSH 文案修订重提审核中；图标与界面保持上一版原样）；配套网关插件 [dsh-mobile-gateway](https://github.com/suntxy/dsh-mobile-gateway) 版本 `0.4.21`。

## 最新升级

- **0.4.27 · 首次使用引导与已保存电脑（build 43 修复）**：首次打开配对页顶部改为清晰的 3 步引导：① 先在 Mac 的 DSH 里安装 `dsh-mobile-gateway` 网关插件（DSH 默认没有，必须安装并重启 DSH）② DSH 的 设置 → 手机连接 → 生成配对码 ③ 用手机连接。配对记录（含令牌）保存到 Keychain 历史：网络故障或返回配对页后，顶部「已保存的电脑」可一键重新连接，不用重新配对；离线页的「更换或新增电脑（保留已保存记录）」不再清除旧记录；同一台电脑重新配对会更新原记录。
- **0.4.27 · 会话里的图片直接进全屏预览**：内嵌图片、Markdown 图片链接与图片结果文件 chip 现在点击即弹出 Photos 风格全屏查看器，**不再先跳进「工作区文件」页再弹全屏**；全屏内黑色加载页 → 图片，关闭一步回会话。`AppState.photoPreview` + RootView 的统一 `.fullScreenCover` 接管（`PhotoPreviewViewer` 直接下载 / 解码 / 展示），不再经过 `FileViewer` 路由。其余文件（代码 / Markdown 等）仍用 0.4.26 的直达会话返回修复；文件浏览器里点图片仍使用文件详情页内的全屏预览。
- **0.4.26 · 文件返回直达会话 + 图片全屏预览**：从会话里点开文件（Markdown 文件链接、inline code 文件提及、结果文件 chip、内嵌图片）后，返回键直接回到原会话，不再先落到「工作区文件」页再按一次返回；从文件浏览器列表点进文件时仍返回列表。图片改为 Photos 风格全屏预览，覆盖整个屏幕（包括 iPad 侧边栏与状态栏）：整张图按屏幕完整适配、双指缩放 1–5×、双击 1×↔2.5×、放大后单指拖动平移、轻点隐藏/显示控制条；关闭/返回一步回会话，全屏内可分享。文件浏览器里的图片页也改为按可用宽度完整适配并支持点按进入全屏；从会话直接点图片会自动进入全屏。
- **0.4.25 · iPad 版改用 DSH 桌面同款常驻侧边栏**：移除 iPad 底部「会话任务 / 定时任务 / 设置」栏，三个入口与工作区 / 会话列表一起放进左侧常驻侧边栏，图标对齐 DSH（时钟 = 定时任务、齿轮 = 设置、加号对话气泡 = 新建会话、panel-left = 收起 / 展开）。侧边栏默认 280pt（可拖拽边界线在 264–420pt 调整并记住；可收起为 56pt 图标轨道），点击会话只切换右侧内容，侧边栏保持固定打开，不再弹出遮罩抽屉；支持侧边栏内搜索 / 折叠工作区。右侧内容区继续自适应铺满；主页改为新会话输入 + 引导，不再重复展示最近会话列表。iPhone 的底部栏、分组抽屉与布局完全不变。
- **0.4.24 · iPad 全宽自适应**：取消 iPad 上 820pt / 760pt / 620pt / 560pt 等固定居中列宽，主页、时间线、定时任务、设置、结果与文件查看器、配对页和离线页都随窗口宽度自适应铺满（沿用各自 12–22pt 的标准内边距）；iPhone 宽度与布局不变。横屏与竖屏即时重排；定时任务的「任务 / 结果」切换条限宽 440pt 并左对齐，不随屏幕无限拉伸；底部 560pt 悬浮 Dock、分组抽屉与浮层保持原设计。更新 `test32_ipadAdaptiveLayout` 验证竖屏与横屏下主页、时间线、定时任务、设置的真实占宽，并新增横屏时间线 / 主页断言。
- **0.4.23 · 回答里的文件链接与图片可在 App 内直接打开**：模型回答里的本地 Markdown 文件链接（`[报告](</Users/.../报告.md>)`、相对路径、`#L24-L30` / `:24` 行号后缀、百分号编码、中文与空格路径）点按即在 App 内文件查看器打开，沿用代码高亮 / Markdown / CSV / 图片 / PDF / 音频视频等全部查看能力；本地 Markdown 图片 `![图表](<...png>)` 现在直接显示为带说明的缩略图卡，点按进入全屏图片查看器（可双指缩放 / 分享）；回答里的 inline code 文件提及（如 `` `report.md` ``、`` `src/config.js` ``）也变为可点文件链接（本轮产物词表 + 路径 / 扩展名保守判断）。HTTP(S) 外链仍交给系统浏览器；工作区外的路径由文件查看器显示明确错误。附带修复浅色主题下文件查看器标题 / 工具按钮白字不可见，并新增 6 条解析单测与 `test33_markdownFileLinksAndImages`。
- **0.4.22 · iPad 尺寸适配**：iPhone 布局保持不变；iPad 上主页 / 会话时间线 / 定时任务使用居中的 **820pt 阅读列**，设置使用 **760pt** 列，配对页 620pt、离线页 560pt；结果查看器 / 任务与终端 900pt、文件查看器 1100pt。底栏在 iPad 上变为居中的 **560pt 悬浮 Dock**（不再横跨 13 英寸屏幕），分组抽屉加宽到 390pt，全局问题提醒 600pt / Toast 620pt 居中。横屏、竖屏、Split View / Stage Manager 窄窗自动回退为全宽；设置中 iPad 显示「这台设备」与 iPad 图标。新增 iPad 专用 UI 验收 `test32_ipadAdaptiveLayout`（竖屏 + 横屏 + 抽屉尺寸断言）。
- **0.4.21 · 任务完成通知不再漏报**：修复「通知已开启，但任务完成后没有通知」。开启「任务结果通知」后，**任意会话正常完成**都会发本地通知（不再只限当前订阅的会话）；App 在前台、其它 tab / 页面或主页时也显示**横幅 + 声音**。网关为每个完成的 turn 生成稳定完成记录并广播**全局 `task_finished`** 帧（无需订阅该会话）；App 用持久去重账本统一处理实时帧、重连 `snapshot.completions` 与 `GET /notifications/completions` 补投，同一完成只通知一次；新增 `BGAppRefresh` 机会式后台补投与后台短时保活。**边界**：仍未内置 APNs 中继——App 被 iOS 完全挂起/杀掉后，通知依赖系统 `BGAppRefresh` 时机或下次打开 App 的补投，真正的远程唤醒需要 Apple APNs 密钥与中继服务。
- **0.4.20 · 提问不再卡住（离线可达 / 延迟回答 / 跳过与全局提醒）**：Agent 调 `ask_user_question` / Plan 审查时，只要手机已配对且有输入权限，网关在手机切后台或 WebSocket 暂时离线时也**保留问题**，桌面端同时作为兜底（手机在线先给 8 秒阅读宽限，离线立即交桌面；谁先答谁生效，手机重新连上时从 `snapshot.pendingQuestions` 取回并继续回答）。定时提问超时后保留为「已继续工作，仍可回答」，迟答通过宿主 `userQuestions.answer` 注入；选项 `(Recommended)/(推荐)` 后缀只用于显示、提交自动去后缀并规范过滤；支持**跳过此题**（空回答语义）与无选项/单选/多选 + 补充说明；等待回答时顶栏/主页活跃卡/分组抽屉/回底浮钮显示「等待回答」，用户不在该会话或暂停在其它 tab / 路由时顶部出现可点按、可收起的**全局问题提醒**，一键回到会话作答。
- **0.4.19 · 全局一致性 P2**：底栏改为中性选中态（深色图标 / 文字 + 极淡中性底，去掉蓝色胶囊底，切 tab 带轻触感）；主页分组 / 设置改浮起白圆钮，标题 26pt semibold，输入卡改为 24pt 圆角悬浮白卡与柔和聚焦边线，搜索条与 18pt 会话行去描边；共享 `Card`、`Pill`、Toast 与错误条去边框；设置、定时任务、插件、分组抽屉、文件查看器与 Jobs 统一为浮起白色控件和无描边圆角卡。审批、提问、错误与运行中状态继续保留强调色。
- **0.4.18 · 阅读体验重做（默认浅色）**：新安装默认采用中性低彩度浅色主题（`#F8F8F8` 画布、`#FFFFFF` 浮层、`#EFEFF1` 用户气泡），深色主题同步精修为中性炭黑；会话正文基准 16pt，重构 H1 / H2 / H3、段落间距、悬挂缩进与无边框表格 / 代码块；已完成过程默认收成一行低对比「已完成，用时… ›」，明细点开过程小窗查看，运行中 / 失败 / 停止保留轻量关键步骤；会话顶栏改为悬浮圆形分组钮 + 17pt 标题 + 加号 / 齿轮悬浮胶囊，回到底部改 38pt 圆钮；完成回答下方新增 **复制 / 朗读（本地 TTS，可停止）/ 分享** 操作行。
- **0.4.17 · 顶栏重构与置顶**：会话页右上角改为 **加号**（新建会话）与 **齿轮设置** 菜单；菜单收纳运行环境、结果文件（全部产物）、重命名、导出 Markdown、置顶 / 取消置顶、归档并返回。置顶调用宿主持久化 pin 集合（`POST /sessions/:id/pin`），主页与分组抽屉中置顶会话优先展示并带橙色图钉，时间线标题同步显示；归档会自动取消置顶。
- **0.4.16 · 边缘滑动与展开输入框**：从屏幕左 / 右边缘 16pt 内向内滑可逐级返回或切换「会话 → 定时任务 → 设置」，不干扰页面按钮与横向滚动；点击输入框平滑展开到约三行、最高九行，命令面板 / 附件 / 语音 / 停止 / 发送统一移至输入框下方横排工具条；提问卡出现时自动收起键盘。
- **仓库更新**：App 图标换为 **「M 鲸跃 · 海盐蓝」**——沿用原版 DSH 鲸鱼矢量轮廓（0 处重画），逆时针轻转 10.5°，钴蓝游向水青，右尾侧加一枚圆角珊瑚橙 **M（Mobile）** 徽章，含默认 / 深色 / iOS 18 着色三态；配套的 `dsh-mobile-gateway` 网关插件已迁至独立仓库 [**suntxy/dsh-mobile-gateway**](https://github.com/suntxy/dsh-mobile-gateway)，以 MIT License 开源并与客户端分仓维护。

> 更早的 0.4.13–0.4.15 带来了 GitHub 风格 Markdown 表格 / 任务清单、图片与文件附件、语音输入、交互式 `ask_user_question` / Plan 审查、本地通知与锁屏审批、通知偏好、插件管理与定时任务历史结果；详见下方功能清单。

## 功能

### 会话与交互

- 打开 App 默认进入最近一次会话；底部导航切换「会话任务 / 定时任务 / 设置」；WebSocket 实时流式更新，断线自动重连并热切换可用通道
- **工作区与会话分组**：左上角分组入口对齐 dsh 工作区浏览器 —— 按权威 `sessionIds` 账本列出会话，所有独立会话汇入末尾唯一的「未分组」（不再按 cwd 猜分组）；工作区归属变化经 WebSocket 实时同步，置顶会话在最近列表与所属分组内置顶并显示图钉
- **紧凑中间过程**：主会话只突出用户输入与最终总结；每轮过程收成一行低对比状态 + 用时，最多列出三个活动摘要关键步骤（如「执行了命令」「修改了文件」「已重试模型请求」）。点开过程小窗才显示思考预览、完整工具卡、阶段回复、命令结果与模型重试信息（延迟、原因、错误码）；普通完成轮不再出现「第 N 轮完成」分隔线
- **全宽答复与完整 Markdown**：最终回答铺满时间线宽度；支持标题、列表、引用、代码块、粗斜体、链接、删除线，以及 GitHub 风格 **表格**（列对齐、横向滚动、单元格行内 Markdown）与 **任务清单**（`- [x]` 勾选态、删除线），也支持 `~~~` 围栏与 `1)` 有序列表；**0.4.23 起回答里的本地文件链接、内嵌本地图片与 inline code 文件提及都可直接点开 App 内查看器**
- **整轮历史与轮末改动**：首次加载最近 8 个完整用户轮次（问题、过程、最终答复、轮末改动），向上滚动可每次再取 8 轮，即使一轮有数百条工具事件也不会被截断问题；「本轮改动」默认收起，只显示文件数与 +/− 行数，点开查看逐文件 diff
- **输入与附件**：点击输入框可展开至多 9 行；相册图片自动压到 1600px JPEG（兼容 HEIC），Files 文件单文件 ≤6 MB、一次 ≤8 个、总计 ≤20 MB；图片以原生 image 内容块发送，文件走宿主 `fileUploads` receipt，用户气泡保留附件名。语音输入使用 iOS Speech 本地识别，转写落到可编辑输入框
- **交互式提问与 Plan 审查**：Agent 调用 `ask_user_question` 或提交 Plan 时，输入区上方出现单选 / 多选 / 补充说明 / 跳过卡片与 Plan Markdown 预览；回答后同一轮继续并写入时间线。Plan 审查中 `Approve` 才批准，填写备注会被当作修改反馈（但选择「跳过」不等于同意）；手机离线时问题仍在网关排队、桌面端兜底，手机回来后可在主页「等待回答」或全局提醒中看到并补答；超时后的 timed 提问仍可迟答。仅当手机无配对/无输入权限或全部被撤销时完全交回桌面
- **审批与权限预设**：内联「允许一次 / 本次会话允许 / 拒绝」卡，权限目录直接取自宿主实时 `permissionPresets`（仅可查看 / 工作区内修改 / 完全权限 / 自动审查 EXP 等）；选择完全权限或自动审查需先完成与 dsh 相同的风险确认；切换失败保留上一次已确认的预设
- **模型与命令**：输入区模型下拉实时读取宿主模型目录，选择作用于下一轮并随会话保留；支持命令面板、Worktree / 工作区切换与后台 / 前台 Jobs 的查看、取消、继续
- **会话操作与导航**：顶部加号新建会话，齿轮菜单提供运行环境、结果文件、重命名、导出 Markdown、置顶 / 取消置顶与归档返回；顶栏「运行环境」面板展示工作目录、工作区、模型、权限预设、宿主、后台任务与终端会话并自动刷新；左右边缘滑动手势切换主页面 / 逐级返回
- 宿主注入的 `<system-reminder>` 时间 / 运行时上下文、技能目录、模型切换提示、后台任务 / 子代理通知等系统信息会被过滤，不出现在会话窗口、用户气泡或导出内容中

### 定时任务、通知与插件

- **定时任务**：查看分组任务，立即运行 / 暂停 / 恢复 / 删除；手机可新建与编辑任务，支持 daily / weekly / every / cron / at / after 六种规则与「新会话首次创建后复用 / 每次新会话 / 指定会话」目标；编辑带乐观锁
- **任务 / 结果切换**：顶部胶囊切到「结果」可看历史投递（任务名、规则、触发时间、已触发 / 运行中状态、prompt 预览、目标会话），按投递时间倒序、下拉刷新，点按直接进入该次运行会话；结果页保留总数徽标并隐藏新建按钮
- **任务完成通知（0.4.21）**：开启「任务结果通知」后，**任意会话**正常完成都会发本地通知（当前会话、其它会话、主页/其它 tab 都包括）；前台也显示横幅与声音。网关全局 `task_finished` 帧 + `snapshot.completions` + `GET /notifications/completions` 补投，持久去重保证重连不重复、不丢；离开 App 后先有约 30 秒后台宽限保活，随后由 `BGAppRefresh` 机会式补投（唤醒时机由 iOS 决定）
- **本地通知与锁屏审批**：审批、提问与定时任务通知仍走本地通知；审批通知带「批准一次 / 本次会话允许 / 拒绝」动作（需解锁），点通知回到对应会话；这些通知只在 App 后台保活 WebSocket 时即时送达
- **APNs 边界**：当前未配置 APNs 密钥/中继，App 被系统完全挂起或杀掉时无法立即远程唤醒；`BGAppRefresh` 不保证即时。需要真正的远程推送时另配 APNs 中继
- **通知设置**：实时显示系统通知授权状态，未开启时提供「打开通知」/「去系统设置打开」；「任务结果通知」「任务待确认通知」「定时任务通知」三项独立开关默认全开并保存在本机；定时任务触发由网关 `scheduled_task` 帧发通知，前台显示不遮挡操作 toast 的顶部提醒条
- **插件管理**：「插件」页分「已安装插件」与「官方可选插件」，展示本地化标题 / 描述、版本、组件数、启用状态与官方 / 需下载标签；开关经宿主 `setBundleEnabled` 生效，官方按需插件下载前二次确认；「安装」支持 npm 包名（可带版本）、Git 地址、tarball 或宿主可访问路径，先 `inspect` 预检再确认，由宿主 pnpm 安装并默认启用。核心 / 托管 bundle 与网关自身不可在手机切换，所有写操作要求输入权限

### 工作区与文件

- 工作区文件树与只读查看器：代码 / 文本 / 图片 / PDF / HTML / 音视频；会话「结果与产物」页列出全部工具输出与产物文件
- **代码语法高亮**：C 系、Swift、Python、JS/TS、Go、Rust、Java、Kotlin、Ruby、Objective-C、CSS、HTML/XML、JSON、YAML、TOML、SQL、Shell、Lua、Markdown 等，纯 Swift 实现、零第三方依赖
- **媒体播放**：App 内 AVKit 音视频播放器，支持 Range 流式与拖动，不受预览大小上限限制
- **大文件与大图**：下载进度、大小上限提示（超出预览上限时可分享 / 保存）；HTML / PDF / 图片快速预览
- **分享与复制**：文本分段拉取完整文件后复制；文件落盘后交给系统分享面板发送到其他 App

### 设置与外观

- **会话与交互默认值**（设置主页入口，对齐 dsh General）：
  - **新会话默认权限**：从宿主 `permissionPresets.defaultOptions` 选择（实验性 `auto` 不可设为默认）；只影响之后新建的会话，当前会话不变；经白名单 `POST /settings/default-permission` 写入宿主 `permission.defaultPreset`
  - **新会话默认模型**：从宿主实时模型目录选择；经 `POST /settings/default-model` 调 `agentDefaultModel.saveSelection` 写入宿主配置；未指定模型的新会话立即跟随
  - **繁忙时的发送行为**：插话发送 / 排队发送（对齐 `ui-conversation.busyEnter`）；排队时输入区与发送后均有状态提示
- 主题：**浅色（新安装默认）/ 深色 / 跟随系统**；深色已精修为中性炭黑，显式深色或跟随系统的选择会保留
- 字体大小三档（小 / 中 / 大，默认跟随系统），全局即时生效；语言：跟随系统 / 简体中文 / English；连接胶囊实时显示在线延迟
- **M 鲸跃 · 海盐蓝新图标**：沿用原版 DSH 鲸鱼矢量轮廓，逆时针轻转 10.5°，钴蓝 → 水青渐变，珊瑚橙圆角 M 徽章标示 Mobile；提供默认 / 深色 / iOS 18 着色三态，矢量源稿在 `tools/app-icon/`，生成脚本 `tools/make_app_icon.py` 可复现
- 仅作声明用途的 Privacy Manifest，无统计、广告或第三方 SDK；完整无障碍标识与覆盖主要流程的 XCUITest 验收测试

## 截图

> 以下截图取自 0.4.19 的内置 mock 网关环境（`MOCK` 标签表示演示模式）。

| 主页 · 会话列表 | 阅读体验 · 紧凑过程与回答操作 |
| :---: | :---: |
| <img src="docs/screenshots/01-home.png" width="280"> | <img src="docs/screenshots/02-timeline.png" width="280"> |
| **定时任务 · 任务 / 结果** | **分组与会话** |
| <img src="docs/screenshots/06-schedules.png" width="280"> | <img src="docs/screenshots/03-groups.png" width="280"> |
| **插件管理** | **设置** |
| <img src="docs/screenshots/07-plugins.png" width="280"> | <img src="docs/screenshots/04-settings.png" width="280"> |

## 环境要求

- iOS 17.0 及以上（iPhone / iPad）
- Xcode 16 及以上（本项目在 Xcode 27.1 上开发与验证）
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) 2.46+（仅在修改 `project.yml` 后需要重新生成工程）
- Mac 端：DeepSeek Harness 桌面端 + 独立仓库的 [`dsh-mobile-gateway`](https://github.com/suntxy/dsh-mobile-gateway) 插件；从源码测试 / 打包需要 Node.js 20+（`npm ci` 安装依赖）
- 重新生成 App 图标（可选）：Python 3 + Pillow + 本机 Chrome / Chromium（或用 `CHROME_BIN` 指定路径）

## 从源码构建（开发者）

> App Store / TestFlight 用户无需构建；网关安装与配对见文档最前面的 [连接配置](#connection)。

```bash
git clone https://github.com/suntxy/dsh-mobile-ios.git
cd dsh-mobile-ios

# 直接用 Xcode 打开（工程文件已提交）
open DshMobile.xcodeproj

# 可选：修改 project.yml 后重新生成工程
brew install xcodegen
xcodegen generate
```

1. 在 Xcode 选择 target **DshMobile** → Signing & Capabilities：
   - 把 **Team** 改为你自己的 Apple Developer 团队（免费个人团队也可用于模拟器 / 真机调试，但无法上传 TestFlight）；
   - 如 Bundle ID `com.adriansunny.dshmobile` 与账号冲突，改成你的反向域名标识（同步修改 `project.yml` 的 `PRODUCT_BUNDLE_IDENTIFIER` 后重新生成）。
2. 选择模拟器或真机运行 App。

> 本地调试客户端时不必连接真实宿主：克隆独立网关仓库后，在其目录执行 `npm ci && DSH_MOBILE_LAN=0 npm run mock`，会在 `127.0.0.1:30800` 启动完整 mock 网关。网关安装、配对与配置见顶部 [连接配置](#connection)。

### 命令行构建与归档

```bash
# 模拟器构建
xcodebuild build -project DshMobile.xcodeproj -scheme DshMobile \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro' \
  -derivedDataPath build/DerivedData

# Release 归档（上传 App Store Connect / TestFlight 需付费开发者团队与分发证书）
xcodebuild archive -project DshMobile.xcodeproj -scheme DshMobile \
  -configuration Release -destination 'generic/platform=iOS' \
  -archivePath build/DshMobile.xcarchive -allowProvisioningUpdates
```

> 若本机沙箱导致 Swift 宏插件（`swift-plugin-server`）报 `malformed response`，可在命令后追加 `OTHER_SWIFT_FLAGS='$(inherited) -disable-sandbox'`。

### 重新生成 App 图标

```bash
python3 tools/make_app_icon.py --check-only   # 只校验已提交的三态 PNG 与 Contents.json
python3 tools/make_app_icon.py                # 从 tools/app-icon/*.svg 渲染并刷新 docs/screenshots/05-app-icon.png
```

脚本用无头 Chrome / Chromium 渲染自包含 SVG（`CHROME_BIN` 可覆盖路径）；图标源稿是 `tools/app-icon/AppIcon-{light,dark,tinted}.svg`，生成结果是 1024×1024 RGB 无 alpha PNG（tinted 为精确中性灰阶）。提交的 PNG 已包含在仓库里，正常构建 App 不需要运行此脚本。

## 目录结构

```
.
├── DshMobile.xcodeproj/         # Xcode 工程（由 XcodeGen 生成并提交）
├── DshMobile/
│   ├── App/                     # 入口、主题、共享组件、Markdown、设置、朗读、英文文案
│   ├── Models/                  # 会话 / 时间线 / 文件 / 主机 / 插件 / 定时任务等模型
│   ├── Networking/              # APIClient、StreamClient（WS）、LanDiscovery、FileDownload、KeychainStore
│   ├── State/                   # AppState 及 Connection / WebSocket / Sessions / Pairing / Schedules / Plugins 扩展
│   ├── Views/                   # Home / Timeline / Schedules / Plugins / Settings / FileViewer / MediaPlayer 等
│   ├── Assets.xcassets/         # M 鲸跃 AppIcon（light / dark / tinted）、AccentColor、LaunchBackground
│   ├── en.lproj/, zh-Hans.lproj/
│   ├── PrivacyInfo.xcprivacy    # 不追踪、不收集数据、UserDefaults CA92.1
│   └── Info.plist
├── DshMobileTests/              # Swift XCTest 单元测试（48 条）
├── DshMobileUITests/            # XCUITest 验收测试（33 条，test32 仅 iPad）
├── tools/app-icon/              # 三态 AppIcon 矢量源稿（light / dark / tinted）
├── tools/make_app_icon.py       # SVG → 1024px PNG / 圆角预览 / 校验
├── ARCHITECTURE.md              # 架构设计与数据流
├── docs/screenshots/            # README 截图
└── project.yml                  # XcodeGen 工程定义
```

更多架构细节见 [ARCHITECTURE.md](ARCHITECTURE.md)；网关源码、API 与安全说明见独立仓库 [suntxy/dsh-mobile-gateway](https://github.com/suntxy/dsh-mobile-gateway)。

## 连接与安全说明

- **配对与令牌**：配对后桌面端网关下发设备令牌，App 存进 iOS 钥匙串（`KeychainStore`）；REST 使用 `Authorization: Bearer`，`GET /files/raw` 与 WebSocket 按各自鉴权约定传令牌。可在桌面端随时吊销单台或全部设备
- **局域网明文**：局域网直连使用明文 HTTP / WS（`NSAllowsArbitraryLoads`），只建议在可信 Wi‑Fi 使用；远程建议用 Tailscale（WireGuard 加密）
- **网关边界**：配对码 6 位 / 5 分钟 / 一次性且只存哈希；设备令牌与配对码不写日志；文件访问有工作区与 `~/.dsh/artifacts` 路径围栏；桌面管理接口仅回环或宿主同源桌面面板可访问；宿主设置写入口只有 `permission.defaultPreset` 与 `agent-default-model` 两个白名单
- **最小化数据**：App 无统计、广告或第三方 SDK，不向开发者收集数据；所有会话与文件只在你自己的 iPhone 与 dsh 主机之间传输。详见 `DshMobile/PrivacyInfo.xcprivacy`
- **权限用途**：相机仅用于扫描配对二维码；本地网络仅用于 Bonjour 发现与连接 dsh 主机；麦克风 / 语音识别仅用于语音输入

## 测试

最新覆盖：**48** 条 Swift 单元测试（`DshMobileTests`）、**33** 条 XCUITest 验收用例（`DshMobileUITests`，其中 test32 仅 iPad 运行）、**98** 条网关 Node 测试（独立仓库 `dsh-mobile-gateway` 的 `test/`）。

```bash
# 网关：克隆独立仓库并运行单元 / 契约 / 通道测试（零外部服务）
git clone https://github.com/suntxy/dsh-mobile-gateway.git
cd dsh-mobile-gateway && npm ci && npm test

# 终端 1：启动 UI 测试用 mock 网关（127.0.0.1:30800）
cd dsh-mobile-gateway && DSH_MOBILE_LAN=0 npm run mock

# 终端 2：在 iOS 仓库根目录运行 iOS 单元测试 + XCUITest（mock 已在运行时）
xcodebuild test -project DshMobile.xcodeproj -scheme DshMobile \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro'
```

`DshMobileTests` 覆盖时间线纯函数、标题派生、权限映射、偏好持久化、分组、滑动导航等；`DshMobileUITests` 通过 `-uitest-*` 启动参数连接网关仓库 `mock/` 提供的 mock 网关，覆盖配对、会话、审批、紧凑过程小窗、设置与默认值、插件管理、文件预览、媒体播放、边界滑动、输入框展开、置顶、全局一致性截图与离线提问等流程。

## 路线图

- [x] 局域网 Bonjour 自动发现 + Tailscale 远程 + 自动切换
- [x] 文件树与代码 / 图片 / PDF / HTML / 音视频预览
- [x] 语法高亮、流式媒体播放、大文件进度与上限
- [x] 字体三档与中英文切换
- [x] App 图标（M 鲸跃 · 海盐蓝，含深色 / 着色三态）、隐私清单、TestFlight 准备
- [x] **开源配套网关插件**（独立仓库 [`suntxy/dsh-mobile-gateway`](https://github.com/suntxy/dsh-mobile-gateway)，MIT）
- [ ] 上架 TestFlight 公测

## 隐私与支持

- [隐私政策 PRIVACY.md](PRIVACY.md)
- [支持与常见问题 SUPPORT.md](SUPPORT.md)
- 公网地址：<https://github.com/suntxy/dsh-mobile-ios/blob/main/PRIVACY.md> · <https://github.com/suntxy/dsh-mobile-ios/blob/main/SUPPORT.md>
- App Store 上架资料与审核备注见 [`AppStore/`](AppStore/README.md)

## 许可

iOS 客户端基于 [MIT License](LICENSE) 开源；配套网关插件在独立仓库 [suntxy/dsh-mobile-gateway](https://github.com/suntxy/dsh-mobile-gateway/blob/main/LICENSE) 以 MIT License 开源。DeepSeek、DeepSeek Harness 及相关标识归其权利人所有，本项目为非官方社区客户端。
