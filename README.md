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
  <img src="https://img.shields.io/badge/iOS-17.0%2B-blue" alt="iOS 17.0+">
  <img src="https://img.shields.io/badge/Swift-5.0-orange" alt="Swift 5.0">
  <img src="https://img.shields.io/badge/license-MIT-green" alt="MIT">
  <img src="https://img.shields.io/badge/version-0.4.19%20(20)-lightgrey" alt="0.4.19 (20)">
</p>

---

## 简介

**dsh mobile** 是一个用 SwiftUI 编写的原生 iOS 客户端，用来连接运行在 Mac 上的 [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness)（`dsh`）桌面端。

它不直接连接 dsh，而是通过一个配套的 dsh 网关插件（`dsh-mobile-gateway`，单独维护，不在本仓库）把会话、工具调用审批、工作区文件与结果以 HTTP / WebSocket 暴露给手机：

- **同 Wi‑Fi 局域网**：Bonjour / mDNS 自动发现 `_dsh-mobile._tcp.local`，明文直连，无需手动填 IP；
- **异地远程**：自动复用 Tailscale 已开放端口（`tailscale serve`），不新增端口；
- **网络自动切换**：出门/回家时在局域网与 Tailscale 之间自动切换并保持连接，主页胶囊与设置页实时展示两条链路状态与操作提示；
- **配对**：扫描桌面端「手机连接」二维码（`dshmobile://` URL Scheme）即可完成配对，令牌保存在系统钥匙串。

> ⚠️ 本项目是社区非官方客户端，与 DeepSeek 官方无关。当前版本 `0.4.19 (20)`，处于测试阶段。

## 功能

### 会话与交互
- 打开 App 默认进入最近一次会话；底部导航栏切换「会话任务 / 定时任务 / 设置」
- 左上角分组入口：与 dsh 工作区浏览器一致 —— 每个工作区按权威 `sessionIds` 账本列出会话，所有不属于任何工作区的独立会话汇入末尾唯一的「未分组」（不再按 cwd 拆成多个伪工作区），工作区归属变化经 WebSocket 实时同步；点按会话直接进入
- **紧凑中间过程**（WebSocket 流式）：主会话只突出用户输入与模型最终总结；每轮过程收敛为一行浅色小字的状态 + 用时，下方最多三个 dsh 活动摘要关键步骤（如「执行了命令」「修改了文件」「已重试模型请求」，按去重调用次数排序）。点状态行或任一关键步骤，才在底部小窗查看本轮过程明细（思考默认单行预览、工具展开复用原详情卡、阶段回复与命令结果按需展开）；思考过程、阶段回复和工具卡不再占据主会话版面，普通完成轮也不再多出「第 N 轮完成」分隔线
- **模型答复全宽排版**：最终回答直接以 Markdown 铺满时间线宽度（与过程条共用同一左边界），去掉原先占据首列的心形/星号头像及其缩进留白；正文、列表、引用与代码块不再整体右移
- **完整 Markdown 渲染**：除标题/列表/引用/代码块/粗斜体/链接/删除线外，新增 GitHub 风格 **表格**（自动按列对齐、横向滚动，单元格继续解析行内 Markdown）与 **任务清单**（`- [x]` 勾选态、删除线）；表格、任务项、`~~~` 围栏与 `1)` 有序列表不再显示为原始 Markdown 文本
- **附件与语音输入**：输入区新增回形针与麦克风——可从相册选择照片（自动缩到 1600px/JPEG，兼容 HEIC）或从 Files 选择文件（单文件 ≤6 MB、一次 ≤8 个、总计 ≤20 MB），待发附件以可移除 chip 展示并随消息一起发送：图片以原生 image 内容块直达 DSH，文件经宿主 `fileUploads` 转 receipt；用户气泡保留 `📎 图片/文件：文件名`。语音输入用 iOS Speech 本地识别，转写文字直接落到可编辑输入框（首次使用会请求麦克风与语音识别权限）
- **交互式 `ask_user_question` / Plan 审查**：Agent 需要提问或提交 Plan 时，输入区上方出现可交互卡片（不是只能看的工具步骤）：支持单选/多选/补充说明与 Plan Markdown 预览；Host turn 会等到回答后继续，同一轮的后续答复与用户回答一同进入时间线。Plan 审查中选 `Approve` 即批准；填写补充说明会作为修改计划反馈（不会误当批准）。无手机在线时自动交还桌面端回答
- **本地通知与锁屏审批**：后台收到审批、提问或当前会话正常完成时发本地通知/声音；审批通知带「批准一次 / 本次会话允许 / 拒绝」动作，可直接在通知上处理（需解锁）；点通知可回到对应会话。仅 App 仍在后台保活 WebSocket 时有效；真正的离线 APNs 唤醒需另配推送中继
- **消息通知设置**：设置主页新增「消息通知」入口，二级页实时显示当前 App 通知是否已开启（读取系统通知授权状态）；未开启时显示「打开通知」/「去系统设置打开」按钮，可请求权限或直达本 App 的系统设置页，返回后自动刷新状态。可分别开关「任务结果通知」「任务待确认通知」「定时任务通知」，三类**默认全开**，保存在本机 UserDefaults；关闭只影响对应本地通知，不影响审批/提问卡片与任务本身。定时任务触发时由网关 `scheduled_task` 帧触发通知（点按进入目标会话），前台显示不遮挡操作 toast 的顶部提醒条
- **插件管理**：设置主页新增「插件」入口（`settings.row.plugins`）→ 插件页显示「已安装插件」与「官方可选插件」两组，每项含本地化标题/描述、版本、组件数、已启用/未启用/需下载/官方标签与开关；关闭开关调用宿主 `setBundleEnabled`，需下载的按需官方插件先二次确认再走 `installBundle`；安装按钮（`plugins.install`）打开表单，支持 npm 包名（可带版本）、Git 地址、tarball 或宿主可访问路径 → 先 `inspect` 预检（显示包名/版本/描述/是否声明插件清单/拒绝原因）→ 确认后由宿主 pnpm 安装并默认启用，安装中保持 App 打开并禁用取消。核心组件、`readOnlyReason` 与手机连接网关自身（`dsh-mobile-gateway`）不出现在可切换列表；所有写操作需输入权限（只读设备拒绝）
- **定时任务「任务 / 结果」切换**：定时任务页顶部新增胶囊横条（`schedules.tab.tasks` / `schedules.tab.results`），默认「任务」显示现有定时任务分组；「结果」显示历史运行结果（`GET /schedules/results` 聚合宿主 `schedule.history`，按投递时间倒序）：任务名、每天/每周/间隔等规则、触发时间、状态（已触发/运行中）、prompt 预览与目标会话名；点按一条结果直接打开当时运行该任务的会话查看完整结果，支持下拉刷新，结果页隐藏新建按钮、保留刷新与结果总数徽标
- **全局一致性 P2（0.4.19）**：底栏改中性选中态（深色图标/文字 + 极淡中性底，去掉蓝色胶囊底；高度略收紧、切 tab 轻触感）；主页分组/设置圆钮改浮起白圆、标题 26 semibold、输入卡改圆角 24 悬浮白卡 + 聚焦柔和边线、搜索条去边框、会话行去描边 18pt 圆角（置顶/图钉保留）；共享 `Card` 去描边 18pt、`Pill` 去描边、Toast 浮起白胶囊、错误条去描边；设置页导航圆钮、行图标 32pt / 15pt 标题、边框收敛；定时任务页顶部按钮合并浮起胶囊、任务/结果分段改中性浮起选中、分组标题中性、任务/结果卡无描边 18pt、操作按钮无描边；插件页顶部浮起圆钮与无描边卡；分组抽屉顶部/新建/关闭按钮浮起圆、分组卡无描边；文件查看器分段胶囊与 Jobs 顶部刷新按钮统一；审批/问题/错误/运行中状态保持原有强调。
- **阅读体验重做（0.4.18 P0+P1 · 默认浅色）**：新安装默认采用中性低彩度浅色主题（`#F8F8F8` 画布、`#FFFFFF` 浮层、`#EFEFF1` 中性灰用户气泡、近黑主文字；主色仅用于发送/链接/运行态/选中）；深色主题同步精修为中性炭黑（`#0B0C0F` / `#14161A` / `#25282D` 气泡），已显式选择深色或跟随系统的用户设置保留。会话正文基准 16、H1/H2/H3 拉开层级、段距约 9、正文行距 5、列表悬挂缩进、表格/代码块去边框；已完成过程默认只保留一行低对比「已完成，用时… ›」，关键步骤与工具明细点开过程小窗查看，运行中/失败/停止仍保留轻量关键步骤；结果文件与改动卡片改无描边柔和浮层，审批/提问/失败保持醒目。会话顶栏左侧悬浮圆形分组钮 + 17pt 标题 + 轻副标题，右侧加号与齿轮合并为浮起胶囊；回到底部改 38pt 圆形按钮（待确认数字角标）；输入区改圆角 24 悬浮白卡 + 柔和阴影、去顶部分隔线、上下文条降对比；每个完成回答下方新增轻量操作行：复制、朗读（本地系统 TTS，可再点停止）、分享。**全局页面与底栏统一留待下一阶段 P2**。
- **会话页右上角按钮重构 & 置顶**：会话页右上角第一个按钮改为 **加号**（`timeline.newSession`，点击关闭当前会话进入新会话主页）；第二个按钮改为 **齿轮设置**（`timeline.sessionSettings`），菜单保留并整理为：**运行环境**（原「会话面板」，标题同步改名，仍含环境信息/后台任务/终端入口）、**结果文件（全部产物）**（打开文件查看器的「结果与产物」页，列出全部工具输出与产物文件）、**重命名**、**导出 Markdown**、**置顶会话 / 取消置顶**、**归档并返回**；新建会话移到加号，旧「任务与终端」改由运行环境面板底部进入，刷新时间线/刷新命令等杂项移出菜单。**置顶**调用宿主持久化 pin 集合（`POST /sessions/:id/pin`，`Session.pinned`），置顶会话在主页最近列表与分组抽屉对应分组内优先靠前并显示橙色图钉标记，时间线标题也显示置顶标记；主页会话行菜单/长按也可置顶/取消置顶；归档自动取消置顶。
- **边缘左右滑动导航**：从屏幕左/右边缘 16 pt 内向内滑动可切换页面且不干扰页面内按钮与横向滚动：右缘左滑依次进入下一个主页面（会话任务 → 定时任务 → 设置）；左缘右滑逐级返回——会话内回主页、设置二级页回设置主页、定时任务「结果」子页回「任务」、再返回上一个主页面（完整路由页面/任务终端、结果、文件预览等先逐层退出）。模态表单保留系统下滑关闭/取消按钮；键盘不拦截边缘手势
- **输入框点击展开与底部工具条**：会话页点击输入框以平滑缓出动画从紧凑单行增高为约三行，继续输入可扩展至 9 行，长内容可完整查看；命令面板、附件、语音、运行中停止与发送按钮统一移到输入框下方横排，多行输入时不再在左侧形成空白列；焦点状态输入框边框高亮；交互问题卡出现时自动收起键盘，保证选项完整可见
- **按完整轮次加载历史**：默认加载最近 8 个用户轮次，每轮一并带出用户问题、完整过程、最终答复与轮末改动；即使某一轮包含数百条工具事件，用户问题也不会被挤到历史页之外。向上滚动后点「加载更早的消息」再取 8 个更早轮次（每次都有可读的用户/模型对话，可连续加载直到最早），加载中显示进度并在完成后自动收起按钮
- 轮末「本轮改动」：读取 dsh `workspace/changes` 摘要，**默认收起**只显示改动文件数量与 +/− 总行数；点开后才列出本轮各文件名与行数，再点文件查看这一轮的逐文件 diff
- 顶栏「会话面板」：运行环境（工作目录、工作区、模型、权限预设、宿主）+ 后台任务（可取消）与终端会话，面板打开期间自动刷新
- 只显示对用户有价值的内容：宿主以 `user/message` 注入的 `<system-reminder>` 时间/运行时上下文、技能目录、模型切换提示、后台任务 / 子代理通知等系统信息不会出现在会话窗口，也不会计入用户气泡或导出内容
- 工具调用审批：内联「确认 / 本次会话允许 / 拒绝」卡片；权限预设直接取自并实时同步 dsh（`permissionPresets`），审批行为由宿主预设决定
- 模型重试可见：解析 `llm/retry` / `llm/retry-started`，重试尝试作为过程关键步骤（如「已重试模型请求 ×2」）进入同一过程条，点开可看延迟、失败原因与错误码
- 模型可随时切换：输入区模型下拉实时读取 dsh 模型清单，选择结果作用于下一轮对话并在会话中保持
- 权限预设切换：顶栏胶囊显示 dsh 当前预设（仅可查看 / 工作区内修改 / 完全权限 / 自动审查 EXP 等），点开选项与 dsh 宿主目录完全一致；选择完全权限或自动审查须先勾选风险确认，切换失败保留上一次已确认的预设
- 命令面板、Worktree / 工作区切换
- 后台与前台任务（Jobs）列表、中断/继续、结果查看；定时任务列表支持立即运行 / 暂停 / 恢复 / 删除

### 工作区与文件
- 工作区文件树、只读查看代码 / 文本 / 图片 / PDF / HTML / 音视频
- **代码语法高亮**：C 系、Swift、Python、JS/TS、Go、Rust、Java、Kotlin、Ruby、ObjC、CSS、HTML/XML、JSON、YAML、TOML、SQL、Shell、Lua、Markdown 等，纯 Swift 实现、无第三方依赖
- **媒体播放**：App 内 AVKit 视频/音频播放器，支持 Range 流式与拖动，不受预览大小限制
- **大文件与大图**：下载进度、大小上限提示（超出预览上限时给出分享/保存建议）；HTML/PDF/图片快速预览
- **分享与复制**：文本分段读取完整文件后复制；文件落盘后通过系统分享面板发送到其他 App

### 设置与体验
- 图标化的精简设置页：每个选项以图标 + 当前状态呈现，减少大段说明文字
- **会话与交互**（设置主页新增入口，对齐 dsh General 的会话/交互分组）：
  - **新会话默认权限**：从宿主 `permissionPresets` 的 `defaultOptions` 选择（同 dsh 设置页；实验性 `auto` 不可设为默认）；仅影响之后新建的会话，当前会话不变；选择完全权限须先完成 dsh 同款风险确认；写操作经白名单 `POST /settings/default-permission` 落到宿主 `permission.defaultPreset`
  - **新会话默认模型**：从宿主实时模型目录选择（经 `POST /settings/default-model` → `agentDefaultModel.saveSelection` 写入宿主配置）；仅影响未指定模型的新会话，主页与新建会话立即跟随新默认
  - **繁忙时的发送行为**：插话发送 / 排队发送（对齐 `ui-conversation.busyEnter`；App 保留原有插话默认，可切换为排队并在输入区显示「发送即插话 / 发送将排队」提示，排队发送时提示「已排队 · 当前轮结束后发送」）
- 主题：深色 / 浅色 / **跟随系统**（与 dsh 主题选项一致；跟随系统时随设备外观实时切换并持久化）
- 字体大小三档（小 / 中 / 大，默认跟随系统），全局即时生效
- 语言设置：跟随系统 / 简体中文 / English
- 连接状态胶囊实时显示在线延迟
- **会话栏精简**：移除会话右上角与输入区重复的权限胶囊，权限选择只保留在输入框工具栏；顶栏保留分组、标题/状态、会话面板与会话菜单
- **Aurora Whale 新图标**：去掉终端窗口/`>_` 造型，改为极光薄荷→水青→蓝紫渐变的原创鲸鱼（深色/默认/iOS 18 tinted 三版）；生成脚本 `tools/make_app_icon.py` 可复现
- 完整无障碍标识与覆盖主要流程的 XCUITest 验收测试

## 截图

> 以下截图来自内置 mock 网关环境（界面中的 `MOCK` 标签即表示演示模式）。

| 主页 · 会话列表 | 时间线与工具审批 |
| :---: | :---: |
| <img src="docs/screenshots/01-home.png" width="280"> | <img src="docs/screenshots/02-timeline.png" width="280"> |
| **代码语法高亮预览** | **设置 · 字体大小 / 语言 / 连接状态** |
| <img src="docs/screenshots/03-code-preview.png" width="280"> | <img src="docs/screenshots/04-settings.png" width="280"> |

## 环境要求

- iOS 17.0 及以上（iPhone / iPad）
- Xcode 16 及以上（本项目在 Xcode 27.1 上开发与验证）
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) 2.46+（仅在修改 `project.yml` 后需要重新生成工程）
- Mac 端：DeepSeek Harness 桌面端 + `dsh-mobile-gateway` 网关插件（本仓库不包含）

## 快速开始

```bash
git clone https://github.com/suntxy/dsh-mobile-ios.git
cd dsh-mobile-ios

# 直接用 Xcode 打开（已提交生成的工程文件）
open DshMobile.xcodeproj

# 可选：修改 project.yml 后重新生成工程
brew install xcodegen
xcodegen generate
```

1. 在 Xcode 中选择 target **DshMobile** → Signing & Capabilities：
   - 将 **Team** 改为你自己的 Apple Developer 团队（免费个人团队也可用于模拟器 / 真机调试，但无法上传 TestFlight）；
   - 如 Bundle ID `com.adriansunny.dshmobile` 与你的账号冲突，改为你自己的反向域名标识（同步修改 `project.yml` 中的 `PRODUCT_BUNDLE_IDENTIFIER` 后重新生成）。
2. 选择模拟器或真机运行。
3. 在 Mac 桌面端 dsh 的「手机连接」页生成二维码，用 App 扫码配对即可开始使用。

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

## 目录结构

```
.
├── DshMobile.xcodeproj/       # Xcode 工程（由 XcodeGen 生成并提交）
├── DshMobile/
│   ├── App/                   # 入口、主题、全局组件、Markdown 渲染、设置、英文文案表
│   ├── Models/                # 会话、时间线、文件、主机等数据模型与 JSONValue
│   ├── Networking/            # APIClient、StreamClient(WebSocket)、LanDiscovery(Bonjour)
│   │                          # FileDownload（流式/落盘下载、进度与上限）、KeychainStore
│   ├── State/                 # AppState（核心状态）+ AppState+Connection/WebSocket/Sessions/
│   │                          # Pairing/Schedules/Devices（领域扩展）、TimelineBuilder
│   ├── Views/                 # Home / Timeline / ResultViewer / FileViewer / MediaPlayer /
│   │                          # SyntaxHighlight / Settings / Pairing / QRScanner / Jobs / ...
│   ├── Assets.xcassets/       # AppIcon（浅色 / 深色 / 着色）、AccentColor、LaunchBackground
│   ├── en.lproj/, zh-Hans.lproj/  # InfoPlist 本地化
│   ├── PrivacyInfo.xcprivacy  # 隐私清单（不追踪、不收集数据、UserDefaults CA92.1）
│   └── Info.plist
├── DshMobileUITests/          # XCUITest 验收测试
├── ARCHITECTURE.md            # 架构设计：分层、状态流、连接通道、审批与测试策略
├── tools/make_app_icon.py     # App 图标生成脚本（PIL + numpy，可复现）
├── docs/screenshots/          # README 截图
└── project.yml                # XcodeGen 工程定义
```

架构设计见 [ARCHITECTURE.md](ARCHITECTURE.md)。

## 连接与安全说明

- **配对与令牌**：配对后桌面端网关下发设备令牌，App 将其保存在 iOS 钥匙串（`KeychainStore`），后续 REST 请求使用 `Authorization: Bearer`，`GET /files/raw` 与 WebSocket 握手沿用现有鉴权约定；可在桌面端随时吊销设备。
- **局域网明文**：为降低家庭局域网使用门槛，局域网直连使用明文 HTTP / WS（`NSAllowsArbitraryLoads`），请仅在可信网络中使用；远程访问建议走 Tailscale（WireGuard 加密）。
- **最小化数据**：App 不接入任何统计、广告或第三方 SDK，不向开发者收集任何数据；所有会话与文件数据只在你的 iPhone 与你的 dsh 主机之间传输。详见 `DshMobile/PrivacyInfo.xcprivacy`。
- **权限用途**：相机仅用于扫描配对二维码；本地网络仅用于 Bonjour 发现与连接你的 dsh 主机。

## 测试

`DshMobileTests` 覆盖时间线纯函数（阶段回复收纳、重试行与计时、最多三个关键步骤、实时流防串台）、dsh 标题派生、权限映射、主题/发送行为偏好等 29 条单元测试。`DshMobileUITests` 是一套端到端 XCUITest 验收测试（配对、会话、审批、紧凑过程小窗、设置与默认值、文件预览、语法高亮、媒体播放、下载上限、设置持久化等 17 条），运行时依赖 mock 网关环境与启动参数（`-uitest-*`），mock 网关不在本仓库内，因此克隆后需接入你自己的网关或 mock 才能跑通全部用例。

```bash
xcodebuild test -project DshMobile.xcodeproj -scheme DshMobile \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro'
```

## 路线图

- [x] 局域网 Bonjour 自动发现 + Tailscale 远程 + 自动切换
- [x] 文件树与代码 / 图片 / PDF / HTML / 音视频预览
- [x] 语法高亮、流式媒体播放、大文件进度与上限
- [x] 字体三档与中英文切换
- [x] App 图标（含深色 / 着色）、隐私清单、TestFlight 准备
- [ ] 上架 TestFlight 公测
- [ ] 配套网关插件开源

## 许可

本项目基于 [MIT License](LICENSE) 开源。
