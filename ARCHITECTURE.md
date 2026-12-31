# dsh mobile iOS — 架构设计（v0.4.27）

> English summary at the end. 配套文档：独立网关仓库 [`suntxy/dsh-mobile-gateway`](https://github.com/suntxy/dsh-mobile-gateway) 的 [README](https://github.com/suntxy/dsh-mobile-gateway#readme)（网关协议、安装与安全边界）。

## 1. 设计目标

- **单状态容器 + 纯函数派生**：所有跨页面共享的运行时状态集中在 `AppState`（`@MainActor ObservableObject`），视图只读状态、调用动作方法，不直接碰网络或 WebSocket。
- **领域分层而非按页面分层**：`AppState` 本体只保留状态存储、派生属性与生命周期（登录/登出/路由/Toast），每个业务域拆成独立扩展文件，状态变更路径唯一、便于审计。
- **网络与状态解耦**：`APIClient`（REST）与 `StreamClient`（WebSocket）只负责传输与重连，不理解会话语义；帧到状态的归约由 `AppState+WebSocket` 完成，时间线展示完全由 `TimelineBuilder` 纯函数从事件推导。
- **对宿主宽容**：网关/宿主字段缺失或形态变化不应让 App 崩溃或卡死；状态合并以宿主快照为真相，实时帧为增量。

## 2. 分层与依赖方向

```
┌──────────────────────────────────────────────────────────────────────┐
│ Views (SwiftUI)   RootView / HomeView / TimelineView / SettingsView … │
│   @EnvironmentObject app: AppState, settings: AppSettings            │
└───────────────┬──────────────────────────────────────────────────────┘
                │ 读取 @Published 状态 / 调用动作方法（单向）
┌───────────────▼──────────────────────────────────────────────────────┐
│ State 层                                                              │
│   AppState.swift              状态存储 · 派生视图 · 路由 · Toast · 登出 │
│   AppState+Connection.swift   stream 绑定 · 候选探测 · 通道监控/切换    │
│   AppState+WebSocket.swift    WS 帧归约（快照/事件/流式/审批/resync）  │
│   AppState+Sessions.swift     列表/详情/分页 · 归一化 · 发送 · 审批/模式 │
│   AppState+Pairing.swift      配对探测 · 二维码/深链                    │
│   AppState+Schedules.swift    定时任务                                  │
│   AppState+Devices.swift      设备列表 · 主机概览                       │
│   TimelineBuilder.swift       纯函数：事件+审批+流式 → [TimelineItem]    │
└───────┬───────────────────────────────┬──────────────────────────────┘
        │                               │
┌───────▼─────────────┐   ┌─────────────▼──────────────┐   ┌────────────┐
│ Networking          │   │ Models                     │   │ App 支撑    │
│ APIClient (REST)    │   │ Models / JSONValue /       │   │ Theme /    │
│ StreamClient (WS)   │   │ ChannelStatus              │   │ AppSettings│
│ LanDiscovery        │   │                            │   │ L10n /     │
│ FileDownload        │   │                            │   │ Components │
│ KeychainStore       │   │                            │   │ Markdown   │
└─────────────────────┘   └────────────────────────────┘   └────────────┘
```

依赖只向下：Views → State → Networking / Models / App 支撑。`Networking` 不引用 `State`，`Models` 不引用其它层；`TimelineBuilder` 不依赖 `AppState`，可独立测试。

## 3. 文件与职责

### 3.1 `DshMobile/App/`
- `DshMobileApp.swift`：`@main` 入口，注入 `AppState` / `AppSettings`，处理 `onOpenURL`（`dshmobile://pair?...`）与前后台切换。
- `AppSettings.swift`：外观（浅色/深色/跟随系统，0.4.11 起 `effectiveIsDark` 按设备外观解析 `system`）、语言（中/英/跟随系统）、字号（小/中/大）、繁忙发送行为（`BusyEnterBehavior`：`steer` 默认 / `queue`，持久化 `dshm.busyEnter`）；`revision` 变化触发整棵视图树重建，使 `L10n.t/f` 与 `Font.dshScaled` 即时生效。
- `Theme.swift`：语义色板 `Palette`（浅色对齐 dsh 风格）、字体缩放、`AppMotion`（`-uitest-static` 下关闭动画）。
- `LocalizationEnglish.swift`：英文文案映射表；`Components.swift` / `MarkdownText.swift`：通用组件与 Markdown 渲染。

### 3.2 `DshMobile/Models/`
- `Models.swift`：`Session`、`SessionDetail`、`SessionEvent`、`Approval`、`ResolvedApproval`、`Me`、`HostInfo`、`ModelCatalog`、`ScheduleEntry`、`DeviceInfo` 等 `Codable` 模型。`Workspace.sessionIds` 对应 dsh 工作区的权威归属账本（网关 0.4.8+）。
- `WorkspaceGrouping.swift`：纯函数分组，对齐 dsh `client-ui-workspace/src/client/tree.ts` 的 `groupByWorkspace`：每个工作区按其 `sessionIds` 取成员，不在任何账本中的可见会话汇入末尾唯一的「未分组」；**不按 cwd 猜归属**；归档隐藏、blank「新会话」仅当前选中项可见；组内按更新时间倒序（dsh 默认 `updated`），工作区保持 host 顺序。旧网关无 `sessionIds` 时退回用 `Session.workspaceId`（同样来自 dsh 账本）。
- `PermissionPresets.swift`：dsh 权限预设模型（`PermissionPresetOption` / `PermissionCatalog` / `PermissionPresetResponse`）与 `PermissionPresetDisplay`（对齐 `dsh client-ui-permission-presets`：内置 value → 仅可查看 / 工作区内修改 / 完全权限 / 自动审查 EXP；宿主自定义 name 优先；kebab-case → Title Case；`auto` 始终显示实验标签）。
- `WorkspaceChanges.swift`：dsh `workspace/changes` 的本轮改动模型（`WorkspaceChangesSummary` / `WorkspaceChangedFile` / `WorkspaceFileDiff`）；`WorkspaceFileDiff.unifiedPatch` 把宿主 hunks 还原为既有 `DiffView` 使用的 unified diff。
- `StepGroupSummary.swift`：对齐 dsh `process-activity.ts` / `step-process.ts` 的工具活动分类、计数排名与「已读取文件并执行了命令」式标题合成（含实时「正在…」文案）；0.4.11 增加手机侧 `.retry` 活动类（模型重试也能占关键步骤名额），`liveTitle(for:)` 与 settled 标题分离。
- `JSONValue.swift`：任意 JSON 值（`decode` 辅助）；`ChannelStatus.swift`：`ChannelKind` / `ChannelProbe` / `ChannelsPayload`。

### 3.3 `DshMobile/Networking/`
- `APIClient`：`/mobile-api/v1` REST 封装。统一处理 host 归一化、Bearer 鉴权、超时、401 → `APIError.unauthorized`、业务错误 `code/message`；`update(host:token:)` 对 token 采用「传 nil/空即清除」语义，避免登出后残留旧令牌。
- `StreamClient`：WebSocket `/stream`。指数退避 + 抖动重连、心跳（15s ping / 45s 无活动判死）、`since` 断点续传、关闭码 4001（设备吊销）与 401 不上报重连。所有回调切回主线程。
- `LanDiscovery`：Bonjour `_dsh-mobile._tcp` 发现并解析局域网地址（仅在用户打开配对页时运行）。
- `FileDownload`：`FileStreamDownloader`（带进度与上限的内存下载，供图片/PDF/HTML 预览）与 `FileDiskDownloader`（落盘流式下载，供分享大文件）。
- `KeychainStore`：令牌存 Keychain（`AfterFirstUnlockThisDeviceOnly`），主机/候选地址/设备名/上次工作区与模型存 UserDefaults。

### 3.4 `DshMobile/State/`
| 文件 | 职责 | 关键入口 |
| --- | --- | --- |
| `AppState.swift` | 唯一的存储声明处：`@Published` 状态、派生属性（`timeline`、`statusLine`、`currentModel` 等）、`signOut/unpair/resetAllState`、路由、剪贴板、Toast、`errorText` | `resetAllState()` 必须覆盖所有瞬时标志（loading/sending/busy/toast） |
| `AppState+Connection.swift` | 候选地址排序（LAN → Tailscale → 回环）、`/me` 探测、通道探测与自动热切换（12s 前台循环）、`boot/retryConnection`、WS 重连阶梯触发的 `failoverToBestCandidate`、stream 启停与连接态映射 | `boot()`、`probeChannelsAndMaybeSwitch()`、`onForeground()` |
| `AppState+WebSocket.swift` | 帧归约：`hello/snapshot/sessions/workspaces/session/event/chunk/approval/approval_resolved/resync/error`；`workspaces` 帧实时替换工作区账本；流式文本与思考拼接；事件入库（经 `TimelineBuilder.isRenderableEvent` 过滤）；回合结束后的详情/差异刷新 | `handleFrame(_:)` |
| `AppState+Sessions.swift` | 列表/归档列表/搜索（带代际号防并发覆盖 loading）、会话详情与事件分页（replace/merge）、`send/stopTurn`、`decide`、`setPermissionPreset`（dsh `/permission`，成功后用返回 session 更新；失败保留已确认值）、`setModel`、新建/重命名/归档、会话归一化与合并 | `openSession`、`loadSession(mode:)`、`send(text:)` |
| `AppState+Pairing.swift` | 主机探活 `/health`、`pair()` 依次尝试候选地址、深链解析 | `pair(host:code:deviceName:)` |
| `AppState+Schedules.swift` | 定时任务列表/立即运行/启停/删除，按 id 记录 busy 集合 | `refreshSchedules()` |
| `AppState+Devices.swift` | 已配对设备列表、本机改名、吊销其它设备、主机概览 | `refreshDevices()` |
| `AppState+Settings.swift` | 宿主白名单设置：`setDefaultPermissionPreset`（`POST /settings/default-permission`，校验 `defaultOptions`/桌面授权，更新本地 catalog）、`setDefaultModel`（`POST /settings/default-model`，更新 overview/model catalog 并清 `lastModelKey` 让主页跟随）、`refreshDefaultSettings` | `setDefaultPermissionPreset(_:)`、`setDefaultModel(provider:model:)` |
| `TimelineBuilder.swift` | 纯函数时间线：事件 → `[TimelineItem]`；系统提示剥离与用户消息可见性过滤；0.4.11 把一轮过程收敛为单个 `.process(id:run:)`：`ProcessRun`（起止时间/阶段/步骤）+ `ModelRetryStep`（`llm/retry` / `llm/retry-started`），阶段回复作为 `.note` 收纳，正常完成轮不产生分隔线；停止/错误/达到最大输出仍保留提示；工具运行中丢弃重复 stage 流式缓冲；按事件 `seq` 插入 `.turnChanges` | `build(...)`、`isRenderableEvent(_:)` |

> 约定：`AppState` 的存储属性只能写在 `AppState.swift`；扩展文件仅通过内部方法修改状态。视图层禁止写入 `AppState` 的内部簿记属性（`lastFrameSeq`、`missedCursor`、`knownApprovalAids` 等）。

## 4. 关键数据流

### 4.1 启动与连接编排
```
DshMobileApp.task → app.boot()
  ├─ store 无凭据 → phase = .pairing
  ├─ probeBestCandidate()：按 [LAN, /dsh-mobile 变体, Tailscale, 回环] 顺序 GET /me（各自短超时）
  │    401 → signOut(toPairing) 立刻中止；全部失败 → phase = .offline(unreachable)
  ├─ applyActiveHost(host) → api.update(host, token) + store.host
  ├─ phase = .main → startStream()（WS since=lastFrameSeq）→ startChannelMonitorIfNeeded()
  └─ refreshAll()（me / sessions / models+workspaces+overview+commands）→ openLatestSessionIfNeeded()
```

### 4.2 WebSocket 帧 → 状态（`AppState+WebSocket`）
- `lastFrameSeq` 单调整数：非 `hello` 帧带 `seq` 时推进并 `stream.updateSince`，作为重连 `since`。
- `snapshot`：宿主全量快照（me/sessions/workspaces/pendingApprovals）合并；`pendingApprovals` 以服务端为准，仅保留 2 秒内新到且不在快照中的本地项。
- `session` / `sessions`：经 `normalizeIncoming` 保留本地已知的 `approvalPolicy/policySource/canToggleAuto`，再更新列表、当前会话与归档列表。
- `event`：只接受当前会话；经 `TimelineBuilder.isRenderableEvent` 过滤后按 `seq` 去重有序插入；`turn/end` 清空流式缓冲、置 `running=false` 并异步刷新详情/差异；`turn/start`、`user/message` 置 `running=true`。
- `chunk`：`start` 清空缓冲；`block-start(text|reasoning)` 按块清空；`text-delta/reasoning-delta` 追加；`end(abandoned|error)` 清空并收尾，`end(cancelled)` 仅结束流式态。
- `approval` / `approval_resolved`：更新当前会话 `pendingApprovals`（按 `aid` 去重）、`resolved` 映射及列表/当前会话的 `pendingApprovalCount`；非当前会话仅维护计数。
- `resync`：清空流式缓冲并以 `replace` 重新拉取当前会话详请与事件后重新 `subscribe`；无当前会话则刷新列表。
- `error`：除 `TOO_MANY_SUBSCRIPTIONS` 外以红色 Toast 提示。

### 4.3 事件分页与重同步
- 打开会话：`openSession` 退订旧会话 → 清空会话级状态 → 先 `subscribe` 再 `loadSession(.replace)`（详情 + 最近 200 条事件 + diff）。
- 上滑加载更早：`loadOlderEvents()` 以 `beforeSeq` 拉 200 条，按 `seq` 去重合并。
- 重连成功：`handleWSOpen` → `subscribeCurrent()`（带 `missedCursor`）→ `resyncAfterReconnect()`（me/sessions/当前会话 merge）。
- 前后台：`onForeground` 若 WS 未开则带 `since` 重启并触发 failover 探测，随后探测通道、刷新 me/sessions 并以 `replace` 重载当前会话。

### 4.4 时间线构建管线
```
events ─────────────┐
pendingApprovals ───┤
resolved ───────────┤   TimelineBuilder.build()      collapseSteps()
diffMap ────────────┼─▶ 线性遍历事件 → 原始 items ─▶ 关键步骤折叠 ─▶ [TimelineItem]
streamingText/Reason┤   （用户/助手/思考/工具/分隔/审批/文件）
streamingReasoning ─┤
streamActive ───────┘
```
- 用户消息过滤：`source.kind` 必须是 `user` / `user-rpc` / `user-question-reply`（或缺失）且剥离 `<system-reminder>` 后非空。
- 工具卡片：`tool/call` 建立索引，`tool/result` 按 `toolCallId` 回填（结果文本、退出码、耗时、文件、截断标记）；找不到调用的孤立结果也单独成卡。
- 审批挂载：待审批按 `callId` 挂到对应工具（立即外露、可操作）；未匹配到工具的审批作为独立 `.approval` 卡片追加。
- 折叠规则：思考、已完成工具、非本轮最后一个助手文本收进 `.steps`；用户气泡、回合分隔、等待审批的工具、最终助手文本、文件 chips 留在主流程。

### 4.5 连接通道与自动切换
- 候选地址 = 配对时保存的 `endpoints`（服务端下发 + 链路附带 + 主机及 `/dsh-mobile` 变体）+ 当前 host，经 `normalizeCandidates` 归一化去重并排序：局域网明文 `http`（0）→ Tailscale `https`（1）→ 其它（2）→ 回环（3）；同秩保持原顺序。
- 探测超时按类型区分：回环 1.2s / 局域网 2.2s / 远程 4.0s；401 立即登出，不继续尝试。
- 通道监控：`phase == .main` 且有凭据时每 12s 探测 LAN / Tailscale / 回环（`-uitest-static` 下停用）。结果写入 `channelProbes` 并上报网关 `/channel/report`（供桌面端与设置页展示）；当最优可达通道不是当前通道时就地切换（`applyActiveHost` + `me/hostInfo` 更新 + `missedCursor = lastFrameSeq` + 强制重启 stream），切换后刷新元数据与当前会话。
- 失败切换（failover）：WS 进入 `reconnecting(2)` 或每 6 次重连尝试触发一次全候选探测；`failoverInFlight` 与 `channelProbeInFlight` 互斥避免双探测。
- 离线态：`boot` 探测全部失败 → `phase = .offline`（冷离线页）；主界面内 WS 断线保持 `.reconnecting` 胶囊态，不替换主界面。

### 4.6 审批与确认模式
- 决策入口 `decide(_:decision:)`：`decisionsInFlight` 防重复提交；成功后写入 `resolved` 并移除 `pendingApprovals`，按响应回填会话；宿主返回 `alreadyDecided` 时仅提示幂等；`APPROVAL_NOT_FOUND` 本地清理并按取消处理。
- 权限预设：**唯一真源是 `Session.permissionPreset`**（dsh `permissionPresets.current`）；App 显示标签只由 `PermissionPresetDisplay` + 宿主 `GET /permission-presets` 目录得出（绝不再用 `approvalPolicy` 反推）。`canChangePermission` 同时受设备开关 `me.canToggleAuto`（网关字段 `allowToggleAuto`，语义现为允许切换权限目录）与会话 `session.canToggleAuto` 限制。`setPermissionPreset()` 调 `POST /sessions/:id/permission`，成功后合并返回 session 并更新列表/当前会话；不乐观改值，失败保留上一次已确认预设并 toast。`ModeCapsule` 列出宿主 options，选 `danger-full-access`/`auto` 先弹 dsh 同款风险确认。旧 `approvalPolicy` 仅用于审批卡/工具「自动通过」标记，与权限文案解耦。
- 只读：`me.isReadOnly` 时 `effectivePolicy` 强制 `ask`，发送/审批/切模式入口按权限位拦截并提示。

### 4.8 紧凑过程与宿主默认设置（0.4.11）
- **单轮过程投影**：`collapseSteps` 在一个 turn 内合并思考/工具/阶段回复/重试，输出 `ProcessRun`。`steps` 保留原 `TimelineStep`（`.thinking` / `.tool` / `.note` / `.retry`）；`timed` 元数据来自 `BuildTiming` 的 `turn/start`、`turn/end`、工具 `durationMs`。`ProcessPresentation` 计算状态行（`已完成，用时 X` / `正在运行命令 · X` / `已停止` / `处理失败`）与最多 3 个活动类（按去重调用次数降序，首次顺序破平）；普通完成不输出 `.divider`。`cleanup` 场景（审批/中途输入/工具未完成）维持外露的 `InlineApprovalCard`/`ToolCard` 或 `.running` 直到 turn 结束。
- **UI**：`Views/ProcessView.swift` 的 `ProcessStripView`（无卡片/无底色，tertiary 小字；状态+用时 + 流式 spinner + 至多 3 个轻量 key-step chip；整条与每个 chip 是独立可点按钮）与 `ProcessSheet`（medium/large 底部小窗：本轮过程/按活动过滤；思考默认单行预览、阶段回复 Markdown，工具展开复用 `ToolCard`，重试展示延迟/失败原因/错误码/状态；完整输出按钮先 dismiss 再打开结果查看器）。`TimelineView`/`TimelineRow` 只渲染 `.process -> ProcessStripView`，不再把 `ThinkingBlock` 或旧 `KeyStepsBlock` 放进主时间线。
- **宿主默认写入**：网关新增 `routes/settings.js` 两个白名单 POST；`HostBridge` 通过 `settingsController.describe/mutate('permission', defaultPreset)` 与 `agentDefaultModel.saveSelection` 写宿主 profile；`MockBridge` 用 `defaultPermissionPreset` 驱动新会话、`defaultModel` 驱动 `createSession/model` 并暴露失败注入。`AppState+Settings` 更新本地 catalog/overview/models，清 `lastModelKey`；`HomeView` 的「默认」菜单项改为清除 pin，使后续新会话真正跟随宿主默认。默认权限菜单仅列 `defaultOptions`（不含 `auto`）；完全权限复用 `PermissionConfirmSheet(scope: .newSessionDefault)` 风险确认。
- **发送行为**：`AppState.send` 运行中按 `AppSettings.shared.busyEnter` 发送 `steer`/`queue` 并给出对应 toast；输入区提示随设置切换（0.4.11 保留原有插话默认，不改老用户行为）。

### 4.9 历史分页、改动收起与答复排版（0.4.12）
- **整轮历史分页**：`APIClient.events(..., turns:)` 给 `/sessions/:id/events` 带 `turns=8`；网关 `eventsPageByTurns` 用 DSH `turnWindow` 从 `turn/start` 取最近 N 个完整 turn，并在超过 1500 条原始事件的软预算时只按 `turn/start` 边界裁成后缀（保证最新轮完整、每页有 `user/message` 与最终答复），`nextBeforeSeq`=当前页首条 seq；旧页用 `beforeSeq` 继续向更早轮取。`AppState.loadSession`/`loadOlderEvents` 使用 `historyTurnsPerPage = 8`；加载旧页后同时 `loadWorkspaceChanges`，为旧轮补上「本轮改动」摘要。`hasMoreEvents` 需同时有 `hasMore` 与非空 `nextBeforeSeq`，避免死按钮。`HostBridge.history` 修正为把 `maxMessages` / `beforeSeq` / `turnWindow` 放在 DSH `SessionPageRequest` 顶层并返回 `nextBeforeSeq`；`MockBridge.history` 同样实现 `turnWindow` 边界（旧的 `/events?limit=` 分页保留兼容）。
- **「本轮改动」默认收起**：`TurnChangesCard` 初始 `expanded=false`，只显示「已编辑 N 个文件 / 本轮改动」+ 总增删行数 + 下箭头；点标题切换展开后才渲染 `turn.changes.file.*` 行与「展开全部/收起」，点文件再打开 `TurnChangesSheet`。无障碍标签同样不含文件名。
- **答复全宽排版**：`AssistantBlock` 去掉左侧 24pt 圆形 sparkles 图标和 HStack 9pt 间距，直接是铺满可用宽度的 `MarkdownText`（与紧凑过程条共用 14pt 页面左右边距）；`timeline.assistant`/`timeline.assistant.live` 标识保留，流式空占位仍显示三点「正在生成…」。
- **测试**：网关 **83** 项（新增宿主 `SessionPageRequest` 请求形状/游标、10 轮×130 对噪声的按轮分页/无重复/隐藏注入/预算裁剪）；`test15` 更新为验证改动卡片默认无文件名/文件行、点开后出现文件行再进 diff；新增 `test18_historyLoadMoreAndAnswerLayout`（mock seed 12 轮+最新轮 260 噪声事件：初始 8 个用户气泡含最新问题与回答、答复正文 `minX < 32` 且宽 >300、点加载更早后 12 个气泡含第 1 轮问答、按钮消失）。iOS 单测仍 29 项。

### 4.10 交互闭环：Markdown、附件/语音、提问卡、通知与定时任务（0.4.13）
- **Markdown**：`MarkdownParser` 新增 `.table(headers, rows)`（GFM 管道表 + 对齐分隔行；单元格继续 `InlineMarkdown`）与 `.taskItem(text, done)`；支持 `~~~` 围栏和 `1)` 有序列表。`MarkdownText` 以 `Grid`+横向滚动渲染表格、check 图标+删除线渲染任务项；单测 `MarkdownParserTests` 4 条。
- **附件**：`PendingAttachment`（相册 `PhotosPicker` 选图自动 1600px/JPEG q0.72，Files `fileImporter` 单文件≤6MB；一次≤8个、总≤20MB；`composer.attachment.*` chips 可移除）。`APIClient.input(...attachments:)` 把 `kind/name/mimeType/base64 data` 内联到 `POST /sessions/:id/input`；网关 `normalizeInputAttachments` 校验（单 8MB/总 20MB/body 32MB、image 仅 png/jpeg/webp/gif）并把附件名写进可见用户文本；`HostBridge.input` 组 DSH `PromptContentPart[]`（text + image base64 + fileUploads.upload→file receipt）。`-uitest-attachment-demo` 跳过系统 picker 直接加一张示例图用于 UI 验证。
- **语音**：`SpeechInputController`（`@MainActor`，AVAudioEngine + SFSpeechRecognizer，zh-CN/en-US 随设备语言，支持 on-device 时优先；partial/final 回调写入 `draft`，动效 level；`-uitest-voice-demo` 注入固定转写）。Info.plist 增 `NSMicrophoneUsageDescription`、`NSSpeechRecognitionUsageDescription`；语音按钮 `composer.voice`。
- **提问/Plan 卡片**：网关 `QuestionBroker`（`questions.js`）挂在 `user-questions/request` waterfall；`question`/`question_resolved` WS 帧 + `GET /sessions/:id/questions` + `POST .../answer`；无手机在线/断开时 `next()` 交还桌面。iOS `PendingQuestion/UserQuestionItem/QuestionAnswer`、`AppState+Questions`、`QuestionCard`（单/多选、补充说明、Plan Markdown 预览与 Approve/Keep planning 复用宿主选项；单选 custom 覆盖 selected、空选为跳过；`question.card` 标识只放在标题文本上避免覆盖子按钮标识）。
- **通知/锁屏审批**：`DSHNotifications`（UNUserNotificationCenter delegate）注册 `DSH_APPROVAL`（批准一次/本次会话允许/拒绝，authenticationRequired）与 `DSH_QUESTION`（去回答）categories；`handleApprovalFrame`/`upsertQuestion`/`turn/end(reason=completed)` 触发本地通知；`decideFromNotification` 用 sid/aid 调审批 API 并合并结果；`-uitest-static` 下不请求权限、不弹系统通知。局限：APNs/被系统挂起时无法唤醒（需中转服务），非当前会话的 turn/end 不触发通知。
- **定时任务 CRUD**：`ScheduleDraft` 映射 DSH `ScheduleCreateRequest` / `ScheduleEditRequest`（daily/weekly/every/cron/at/after；`at` 用 `{date,time,time_zone}`；新建目标用 `new_once` 首次创建后复用；`expectedUpdatedAt` 乐观锁）；`ScheduleEditorSheet`（标题、Prompt、规则、工作区/指定会话、错误提示）由 SchedulesView 的 `schedules.new`/`schedule.edit.<id>` 打开；网关 `POST /schedules`、`PATCH /schedules/:id`；`wrapHostError` 将 bare `ScheduleInputError` 映射为 400 `SCHEDULE_INPUT_INVALID`，`session/attachment-invalid`→400 `ATTACHMENT_INVALID`。Mock 新增 `GET /admin/mock/schedules` 供 UI 测试核对。
- **其他**：`TimelineView.topBar` 移除 `ModeCapsule`（仅 composerContextBar 保留一个 `mode.capsule`）；`AppState+WebSocket` 对 `turn/end` 仅在 `reason.kind=='completed'` 时通知；`PendingAttachment` 本地总预算与网关一致。图标为 Terminal Prompt（`tools/app-icon/` 三态 SVG 源稿 + `tools/make_app_icon.py`，默认/dark/tinted 无 alpha，tinted 为中性灰阶）。测试：iOS 单测 **33**、UI **20** 条（新增 test19 markdown/attachments/voice/question、test20 schedules create/edit/delete）。

### 4.11 消息通知设置与定时任务触发通知（0.4.14）
- **偏好模型**：`AppSettings` 新增 `AppNotificationType`（`taskResult` / `taskConfirmation` / `scheduledTask`，默认全 `true`）、三个 `@Published` 开关与 `dshm.notify.<type>` UserDefaults key；`-uitest-reset` 一并恢复默认。`enabledNotificationTypeCount` 供设置主页摘要。
- **权限状态**：`DSHNotifications` 改为 `ObservableObject`，`@Published authorizationStatus` 镜像 `UNUserNotificationCenter.notificationSettings()`；`refreshAuthorizationStatus()` 在进入设置、App 回前台（`SettingsView` `scenePhase == .active`）时刷新。`requestOrOpenSystemSettings()`：未询问→系统授权弹窗；已拒绝→`UIApplication.openSettingsURLString`；`isAuthorized` 覆盖 authorized/provisional/ephemeral。Computed `authorizationTitle/detail` 供页面显示「已开启/未开启」与说明。
- **设置 UI**：`SettingsView.Page.notifications`；主页面新增 `settings.row.notifications`（值 `未开启` / `已开启 · N 类` / `已开启 · 类型全关`）；二级页 `settings.notifications.back`：系统通知状态卡（`settings.notifications.status/detail`、`settings.notifications.open` 按钮）+ 三个 Toggle（`settings.notify.type.<rawValue>`，`.switch`，`toggleStyle` + `accessibilityValue` 已开启/已关闭）。
- **通知门控**：`notifyApproval`/`notifyQuestion` 读 `taskConfirmation`，`notifyTurnFinished` 读 `taskResult`，`notifyScheduledTask` 读 `scheduledTask`；被关闭时直接 return（不写去重集合）。
- **定时任务触发链路**：dsh-schedule 在投递后 emit `schedule/changed`；`HostBridge._wireEvents` 转发 `callbacks.onSchedulesChanged`；网关 `_seedScheduleDeliveries()` 在 `start()` 建立 `lastDelivery` 基线，`_scheduleDeliveriesChanged()`（单飞+重入合并）读取 `bridge.schedules({limit:200})`，`_recordScheduleDeliveries()` 对比 key `deliveredAt|messageId|targetSessionId`，仅新投递广播 `scheduled_task`（`{scheduleId,title,kind,sessionId,deliveredAt,messageId}`，`scope:'all'`）。mock `runSchedule` 同样调用回调。
- **App 消费**：`AppState+WebSocket` `case "scheduled_task"` → `notifyScheduledTask`（`scheduleId|deliveredAt` 去重，点通知打开目标会话）+ 独立 `AppState.scheduledNotice` 顶部非交互 banner（`RootView.scheduledNoticeLayer`，3.2s 自动消失；复用 `ToastMessage.icon`），不覆盖 `AppState.toast`。`resetAllState` 清理该状态与 task。
- **测试钩子**：`-uitest-notify-denied`（默认）、`-uitest-notify-notdetermined`、`-uitest-notify-authorized`；`-uitest-static` 下 `openSystemSettings` 模拟授权成功回写 `.authorized`，避免测试离开 App 进入系统设置。真实路径仍调用 `requestAuthorization` / 系统设置 URL。
- **测试**：`SettingsPreferencesTests` 新增通知开关独立持久化（单测 **34**）；UI 新增 `test21_notificationSettingsStatusAndTypeToggles`、`test22_scheduledTaskDeliveryNotice`（UI **22** 条）；test08 的「已立即运行」toast 与 `scheduled_task` 顶部提醒分离后回归通过。网关 **89** 项测试（新增 scheduled_task 基线/首次/二次投递/编辑不误报）。

### 4.12 插件管理与定时任务历史结果（0.4.15）
- **网关插件层**（`src/routes/plugins.js` + `HostBridge.pluginBundles/setPluginEnabled/inspectPlugin/installPlugin`）：访问真实宿主 `ctx.pluginManager`（`dsh-plugin-manager`）。`GET /plugins` 投影 `listBundles({})`（zh/en `LocalizedText`、version、official/optional/installed/enabled/removable/availability/installTarget/readOnlyReason/error/rows[]/overrideCount；不含 base64 icon）；`POST /plugins/enabled` → `setBundleEnabled`；`POST /plugins/inspect` → `inspect(spec,{})`；`POST /plugins/install` → `installBundle(spec,{enabled:true})`；成功后 WS 广播 `plugins_changed`。全部写路由 `auth + allowInput`（只读拒绝）；不暴露 remove/update/exemptions/配置读写。mock 提供对应 4 个接口与 `/admin/mock/plugins`。
- **HMR 事务兼容**：网关监听器由 HMR 加载器创建，请求回调继承 HMR `AsyncLocalStorage` 标记，plugin-manager 写操作内部 `hmr.runExclusive()` 会报 `HMR transactions cannot be nested`。`HostBridge._outsideHmr()` 读取 `hmr.executing`，当 `getStore()` 为真时用 `als.exit(fn)` 执行 `setBundleEnabled` / `installBundle`（与 HMR watcher 同一机制）；真实桌面宿主探针：启用随安装提供的官方可选 bundle → `application:'applied'` → 列表 enabled=true → 停用 → `applied` → 恢复 disabled，inspect 已安装包返回 refused `already-installed`。
- **iOS 插件模型/状态**：`Models/PluginModels.swift`（`PluginBundle/PluginRowInfo/PluginErrorInfo/PluginInstallTarget/PluginChangeResult/PluginInspection` 等）；`State/AppState+Plugins.swift`：`refreshPlugins(silent:)`、`setPluginEnabled`、`inspectPlugin`、`installPlugin`、`pluginChangeErrorText`（`management-required/unaddressable/unknown-plugin/invalid-spec/already-installed/not-bundle/stop-profile/incompatible-version/unsupported-platform/unexpected-package/operation-error` 等本地化）、`pluginInspectErrorText`；`plugins_changed` WS 触发静默刷新。`APIClient.plugins/setPluginEnabled/inspectPlugin/installPlugin`，install 请求 timeout 240s、资源上限 300s。
- **iOS 插件 UI**：`SettingsView.Page.plugins` + `settings.row.plugins`（摘要「N 个已启用」/「管理插件」/「不可用」）；`Views/PluginsView.swift`：顶部返回/标题/刷新/安装；两分组「已安装插件」（installed 且非 official）与「官方可选插件」；过滤 `isSelfGateway`、`isCoreManaged`、无安装且非官方的核心 bundle；行内 Toggle `plugins.toggle.<name>`（busy 时 ProgressView；`needsDownload` 的开启弹 `confirmationDialog` 后走 `installPlugin(installTarget.spec)`）；`PluginInstallSheet`：`plugin.install.spec` 输入 + 键盘 Done、`plugin.install.inspect` 预检、`plugin.install.preview` 结果、`plugin.install.confirm` 安装并启用、错误 `plugin.install.error`、安装中禁取消/禁下滑关闭，成功 dismiss 并刷新列表。安全确认文案说明插件以 dsh 宿主完整权限运行、仅安装可信来源。
- **定时任务历史结果**：`HostBridge.scheduleHistory(id,{limit,before})` → 宿主 `schedule.history({id,limit,before})`；网关 `scheduleResults({limit})` 读取全部任务（≤200）并并发聚合每任务最近 50 条，按 `deliveredAt` 倒序截断，返回 `{items[{scheduleId,title,kind,status,prompt,scheduledAt,deliveredAt,targetSessionId,messageId}],total,shown,available,truncated}`；路由 `GET /schedules/results?limit=`。`features.scheduleHistory/plugins` 暴露能力。mock `_scheduleHistory` 预置 4 条 + `runSchedule` 追加且 `lastDelivery.messageId` 对齐；`/schedules/results` 路径在 `/schedules` 静态路由注册（不冲突）。
- **iOS 定时任务 UI**：`SchedulesView` 顶部 `sectionBar` 胶囊横条 `schedules.tab.tasks`/`schedules.tab.results`（selected trait、结果总数徽标）；任务页沿用原 ScrollView 分组/新建/编辑/删除/运行；结果页 `Views/ScheduleResultsView.swift`：`AppState.scheduleResults/scheduleResultsTotal/scheduleResultsAvailable/loadingScheduleResults/scheduleResultsError` + `refreshScheduleResults()`；空态/加载/不支持/错误；每条卡片 `schedule.result.<index>` 显示任务名、状态 Pill（运行中/已触发）、规则/本地投递时间（今天/昨天/MM-dd HH:mm）、prompt 预览、目标会话标题；点按 `openSession(targetSessionId)` 进入会话查看完整运行结果；结果页隐藏新建按钮，刷新按当前子页切换，下拉刷新。模型 `ScheduleResultModels.swift`，API `scheduleResults(limit:)`。
- **测试**：iOS 单测仍 34；UI 新增 `test23_pluginManagementToggleAndInstall`、`test24_scheduleTasksResultsBarAndHistory`（UI **24** 条）；`test23` 覆盖插件分组/默认关闭开关/启用写入 mock/预检/安装并默认启用/停用；`test24` 覆盖横条切换、任务列表、历史结果、切回任务、点结果进入目标会话。网关 **91** 项（新增 plugins 5 checks、schedule results 聚合/运行/会话关联）。

### 4.13 边缘左右滑动导航与输入框展开（0.4.16）
- **边缘滑动导航**：`RootView` 顶层叠加 `EdgeSwipeNavigation`（`DshMobile/Views/EdgeSwipeNavigation.swift`，clear 全屏 UIViewRepresentable，仅左右各 16 pt 命中；其余点 hitTest 返回 nil 穿透）。内部 `EdgePanGestureRecognizer`（UIPanGestureRecognizer 子类记录起始 x）+ `gestureRecognizerShouldBegin` 只在水平速度占优时启动；`cancelsTouchesInView` 由覆盖层直接先占用边缘触点，避免滑动结束误触设置行/结果卡片。`AppState.swipeBack()`：路由 → `closeRoute`；抽屉 → 关闭；会话 → `closeSession` 回主页；设置二级页 → 回设置根；定时任务结果 → 切回任务；否则回到上一个主 tab。`AppState.swipeForward()`：主 tab 顺序 chat → schedules → settings（路由/抽屉/设置二级页时不前进）。`SchedulesView` 的 `section` 上移为 `AppState.scheduleSection`，供滑动导航判断子页层级。注意：模态 sheet（插件安装、新建/编辑定时任务等）由系统呈现，不在此覆盖层内，保留系统下滑关闭 / 取消按钮。
- **输入框展开**：`TimelineView.composerRow` 改为纵向卡片：TextField 全宽、`axis:.vertical`，`composerExpanded = inputFocused || !trimmedDraft.isEmpty || !pendingAttachments.isEmpty`；未聚焦且空时 `lineLimit(1...1)` / 最小高 32，点击或已有文字时 `lineLimit(3...9)` / 最小高 76，并用 `.animation(.easeOut(duration: 0.24), value: composerExpanded)` 平滑缓出过渡；焦点边框高亮 accent。长文本在 3–9 行内完整展示并随内容增长。当 `app.currentQuestion?.qid` 变化为交互问题卡时自动 `inputFocused = false` 收起键盘，让 QuestionCard 的选项区域完整可见（避免展开的输入区与键盘挤压卡片内部 ScrollView）。
- **底部工具条**：命令面板、附件、语音按钮与运行中停止、发送按钮移到输入框下方同一 HStack（`composer.paletteButton/attach/voice/stop/send`，原 identifier 保留）；不再作为左侧窄列与多行输入并排，消除左上空白。附件/QuestionCard/上下文条仍在输入框上方。
- **测试**：`DshMobileTests/SwipeNavigationTests.swift` 3 项单测覆盖主 tab 前进/后退、设置二级页、结果→任务优先、路由栈、抽屉优先级与拦截；`test25_edgeSwipeNavigation` 真 UI 手势覆盖主页→定时任务→设置、设置二级页返回、设置根返回定时任务、结果子页返回任务子页、任务根返回会话主页、会话内返回主页；`test26_composerExpansionAndToolbarLayout` 验证未聚焦紧凑高度、点击后缓出动画增高约三行、键盘出现、多行文字完整保留、按钮位于输入框下方且无左侧空白列。UI 总数 **26**；单测 **37**。

### 4.14 会话页右上角重构与置顶（0.4.17）
- **网关置顶链路**：`HostBridge` 在 `workspaceController.follow` 的 baseline/replace 及 `pinned` 增量中维护 `_pinned`（字符串 id 数组，最近置顶在前）；`_toSession`/live `getSession` 带 `pinned`；`pinSession(sessionId, pinned)` 调 `workspaceController.pinSession({sessionId})` / `unpinSession({sessionId})`，立即更新本地 `_pinned` 并触发 `onSessionsChanged/onWorkspacesChanged`。`normalizeSession` 增加 `pinned: Boolean(input.pinned)`。`gateway.listSessionsFor` 与 WS `_broadcastSessions` 排序改为 pinned 优先再 `updatedAt` 倒序；`POST /sessions/:id/pin {pinned}` 走 `auth + allowInput`，归档会清掉置顶。mock 新增 `pinned:false`、`pinSession`（归档拒绝）、归档清置顶、`GET /admin/mock/pins`。
- **iOS 置顶**：`Session.pinned/isPinned`；`AppState.setSessionPinned(sid,pinned:)` 调 `APIClient.pinSession`，更新本地并 `sortSessionsForDisplay`，toast「已置顶/已取消置顶」，失败红 toast；`mergeList` 置顶优先；`WorkspaceGrouping.sortedByRecency` 按 dsh `sectionMembers`（当前 blank → pinned → 其余按更新时间）。`HomeView` 的最近 `SessionRow` 与 `ActiveSessionCard`、`GroupsDrawer.sessionRow`、`TimelineView` 标题显示橙色 `pin.fill`；主页行菜单/长按菜单加入置顶/取消置顶；归档由宿主清除 pinned。
- **会话页顶栏**：`timeline.newSession`（`plus`，动作 `inputFocused=false; app.closeSession()` → Home 新会话页）；`timeline.sessionSettings`（`gearshape`，Menu）保留：运行环境（`showPanel`，`SessionPanelSheet` 标题/加载错误改名「运行环境」）、结果文件（全部产物）（`AppRoute.results` → `FileViewer(initialTab: .results)`，新增路由 case）、重命名（新增 `timeline.rename.field/save` identifier）、导出 Markdown、置顶/取消置顶（仅未归档会话）、归档并返回。移除菜单里的新建会话、任务与终端、刷新时间线与刷新命令；任务与终端仍从运行环境面板 `panel.jobs.all` 进入。
- **测试**：`WorkspaceGroupingTests` 新增置顶排序单测（单测 **38**）；`test27_sessionTopBarSettingsPinAndAllArtifacts` 覆盖加号→主页新会话、齿轮菜单项集合/旧入口移除、运行环境面板、结果文件定位结果与产物页、置顶→toast/时间线标记/宿主 pins 校验、取消置顶、再次置顶→主页行图钉标识、归档并返回→宿主 archived 且清置顶；更新 test04/test15 的菜单入口与新「结果文件（全部产物）」入口；UI 总数 **27**。网关 **92**（新增 pin 列表/宿主校验/取消/归档清置顶/404 用例）。

### 4.15 阅读体验重做 P0+P1（0.4.18）
- **范围**：按确认计划先交付 P0（设计地基/默认浅色/Token）与 P1（会话阅读流），**P2 全局页面一致性、底栏选中态重绘、全站卡片/设置页重构留待下一阶段**。
- **Palette（`App/Theme.swift`）**：浅色改为中性低彩度阅读面：`bg #F8F8F8`、`surface #FFFFFF`、`surface2 #F1F2F4`、`surface3 #E8EAED`、`line/line2 rgba(26,27,30,0.06/0.10)`、`text #1A1B1E`、`muted #6B7078`、`faint #9A9EA6`、`tertiary #92969E`、`accent #4D6BFE`、`accentInk #2F5BD3`、`bubble #EFEFF1`（`bubbleStroke = .clear`）、`codeBg #F0F1F3`、`shadow #1A1B1E 8%`。深色精修：`bg #0B0C0F`、`surface #14161A`、`surface2 #1B1E23`、`surface3 #24282E`、`text #ECEDEF`、`muted #9A9FA8`、`bubble #25282D`（去蓝底）。新增 `floating`（浮起白卡/深炭）与 `quietSurface`（卡片低对比底）；主色只用于真实操作/链接/运行态。
- **默认主题**：`AppTheme` 顺序 light/dark/system；`AppSettings.init` 与 `-uitest-reset` 默认 `.light`；已有显式保存的 `dark` 仍读取为深色。`SettingsView` 外观选项顺序随之更新。
- **Markdown 阅读排版（`MarkdownText.swift`）**：回答 `AssistantBlock` 基准 16；块间距 9；标题 H1 `+5`、H2 `+3`、H3 `+1` semibold，上间距 7/4、下间距 1；正文 `lineSpacing 5` + 可选文本选择；列表 `lineSpacing 4.5`、悬挂对齐（7pt 标记列 + 8pt 间距）；代码块 radius 12、无描边、mono 13、行距 4；表格 radius 12、无重描边；引用走 `line2` 竖条。
- **用户气泡**：`UserBubble` 16pt、行距 4、内边距 14×10、`UnevenRoundedRectangle` 20/20/20/7、`Palette.bubble` 中性灰、无描边。
- **过程降噪**：`ProcessStripView.strip` 仅在 `run.isLive || phase == .error || phase == .cancelled` 时显示 `keyStepsRow`；**已完成**只留一行 `已完成，用时… ›`（无前导勾图标，12.5 常规、muted、chevron faint）；`accessibilityLabel` 仍带 `keySummary`，VoiceOver 可听关键步骤摘要。`ProcessSheet` 内保留关键步骤摘要与全部工具/思考/阶段明细。`turn/end` 分隔线保持不显示正常完成轮。`TurnChangesCard` / `ResultsChipsCard` 改 `quietSurface` + 轻阴影、去描边、图标中性；审批卡 `InlineApprovalCard`、`QuestionCard`、错误/停止状态保持醒目。
- **顶栏**：`TimelineView.topBar` 左圆形 34pt 分组钮（`floating` + 柔影）；标题 17 semibold；副标题状态点 + 11.5 常规；右侧 `HStack(spacing:0)` 包裹加号（`timeline.newSession`）与齿轮设置 Menu（`timeline.sessionSettings`）成 34pt 高浮起胶囊（`floating` + shadow + hairline）；标识与菜单行为不变。
- **回到底部**：`floatingPill` 改 38pt 圆形 `arrow.down` 浮钮（轻阴影/hairline），待确认 >0 显示 amber 数字角标，stream/new 显示 accent 小圆点；identifier 保留、accessibilityLabel 保留语义。
- **输入区**：`composerArea` 去顶部分隔线；`composerContextBar` 模型入口改无底色轻文字（可点区保留、`composer.modelMenu` 不变），运行提示 10.5 faint；`composerRow` 外层改 `floating` 圆角 24 卡片 + `shadow` + 聚焦时 accent 32% 边线；TextField 自身去底色/描边、字号 16、内边距 10×9，紧凑最小高 32 / 展开 76、行数 1…1 / 3…9 行为与动画（0.24 easeOut）保持；底部工具条同卡内、按钮改无描边柔和圆底；仍保留 question 自动收键盘。
- **回答操作行**：`AnswerActionsView`（`Views/AnswerActionsView.swift`）放在完成回答 `AssistantBlock` 下方，图标按钮 `answer.copy` / `answer.readAloud` / `answer.share`，30pt 点击高、faint；复制写入 UIPasteboard + 轻触感 + 1.8s 勾选/「已复制」值 + 按钮 label 变「已复制」；朗读走 `AnswerSpeechController`（`App/AnswerSpeechController.swift`，AVSpeechSynthesizer，CJK 用 zh-CN 其余 en-US，rate 0.94，播放类别 `.playback/.spokenAudio`，再点停止，离开视图停止）；分享复用 `ActivityView`。无点赞/点踩假按钮（宿主反馈接口未提供）。`Components.PressableStyle` 按压 0.82 透明/0.975 缩放；新增 `Haptics.light/soft`。
- **测试**：`test01`/`test15` 更新为「完成后主会话 `process.key.*` 数量为 0」并在过程小窗校验「关键步骤」；`test08` 改为断言新安装默认浅色、切深色、冷启动保持深色、恢复浅色；`test17` 最终恢复浅色；新增 `test28_readingSurfaceDefaultLightAndAnswerActions`：种子会话回答操作行三入口、复制→`已复制`、朗读→`朗读中`→停止、设置默认浅色、深色重进会话截图；UI 总数 **28**；单测 38；网关本轮无改动保持 92/0.4.17。

### 4.16 全局一致性 P2（0.4.19）
- **底栏（`RootView.BottomBanner`）**：选中态改 `Palette.text` 图标/文字 + 极淡中性底（light 5.5% / dark 8.5%），去掉 accent 胶囊底；图标 17、标签 10.5、垂直 padding 6→6/底 3、左右 10；切换 tab 加 `Haptics.light()`；标识/选中 trait 不变。
- **共享组件**：`Card` 去 overlay 描边、圆角 18；`Pill` 去描边（保留 tone 底）；`ToastBanner` 改 `floating` 底 + 阴影、去描边；`ErrorBanner` 去描边保留红色 10% 底；`SectionHeader` 改 12.5 semibold / tracking 0.2 / muted；`PressableStyle` 0.82/0.975；`Haptics` 用于 tab、复制、顶栏加号等轻操作。
- **主页（`HomeView`）**：分组/设置按钮改 34pt `floating` 圆钮 + hairline + 轻阴影；标题 26 bold；MOCK 改中性 Pill；输入卡改 `floating` 圆角 24 + 阴影 + 聚焦 accent 边线，正文字号 16；上下文 chip 去描边；搜索条改 `surface2` 无边框圆角 12；`SessionRow` 去描边圆角 18、内边距 13×11；`ActiveSessionCard` 圆角 18，仅 pending 显示 amber 边线；`ArchivedRow` 去描边、低对比底。
- **设置（`SettingsView`）**：`navBar` 返回钮改 34pt `floating` 圆钮 + 阴影；标题 17；`settingRow` 图标盒 32、文字 15 medium、内边距 14×12、分隔线左缩进 60；`Card` 无边框让分组干净；其余子页继承共享组件。
- **定时任务（`SchedulesView` / `ScheduleResultsView`）**：顶栏标题 26 bold；新建 + 刷新合并进 `floating` 浮起胶囊（`schedules.new`/`schedules.refresh` 不变）；任务/结果分段容器 `surface2`，选中项 `floating` + hairline + 轻阴影，文字改中性（不再 accent 描边/填充），结果数量徽标中性；分组头 12.5 semibold、点 5pt 中性；任务卡去描边圆角 18、padding 14、结束态 72% 不透明度；行动按钮去描边；结果卡去描边圆角 18、padding 14。
- **插件页（`PluginsView`）**：返回/刷新改 `floating` 圆钮 + 阴影；摘要卡与插件行去描边圆角 18、padding 14；安装预览/错误等原有状态色保留。
- **分组抽屉（`GroupsDrawer`）**：背景遮罩浅色 0.24；头部图标改中性 surface2；新建按钮改 plus 浮起圆钮、关闭按钮浮起圆；分组卡去描边圆角 18。
- **文件查看器 / Jobs**：`FileViewer.tabBar` 容器 `surface2` 胶囊、选中 `floating`、去描边；返回改正文色；刷新按钮改 `floating` 圆钮 + 阴影；左右 padding 16；`JobsView` 返回正文色、刷新无描边胶囊、padding 16。
- **未改**：`ProcessSheet` / `TurnChangesSheet` / `ScheduleEditorSheet` / `PluginInstallSheet` / `ResultViewer` 等模态内部主要继承 Token 与 `Card`/`Pill` 变化，未逐个重写其局部装饰；审批、问题、拒绝、错误、运行中等强调色保持。
- **测试**：新增 `test29_globalConsistencyScreens`（浅色主页、分组抽屉展开、定时任务、定时结果、设置、外观、插件页截图与导航往返）；更新计数 UI **29** 条；单测 38、网关 92。P2 后回归通过：test01/08/13/17/27/28 与 test04/19/24/26（见 0.4.19 证据）。

### 4.17 用户提问离线可达、延迟回答与全局提醒（0.4.20）
- **根因**：旧 `QuestionBroker.handleHostRequest` 只在当前有合格 WebSocket 客户端时拦截；手机切后台/断线瞬间，请求直接 `next()` 交给桌面。手机重连后 `pendingQuestions` 为空，卡在原轮 `ask_user_question`，看起来卡住；`ask_user_question` 的 `(Recommended)` 后缀、跳过、超时迟到回答也未对齐桌面。
- **网关 `src/questions.js`**：
  - `_eligibleDevices()` 读 `store.listDevices()`（`allowInput && !readOnly`）；配对设备存在即保留 pending，不再依赖在线客户端。在线手机实时收到 `question`；离线手机重连由 `snapshot.pendingQuestions` / `GET /sessions/:id` / `GET /sessions/:id/questions` 取回。
  - legacy `handleHostRequest` 并行启动桌面兜底 `next()`：手机在线时 `fallbackGraceMs=8000` 后才启动；离线/最后一个客户端断开时立即启动。桌面先答 → `_deliverDesktop` 用同一答案 resolve pending、广播 `question_resolved`；手机先答/迟答 → 直接返回手机答案。无桌面 answerer 时忽略 `next()` 错误继续等手机。请求被宿主取消/abort 时 `_delegate` 清理并抛出取消原因。
  - `wait.timed` 提问超时（`ASK_TIMED_OUT`）在 `_beginAsk` 的 abort 分支保留记录，`state='continued'`，resolve `{kind:'continued'}` 并再次广播 `question`；`answer()` 对 continued 调用 `answerContinued(sessionId, callId, {answers})`，成功后移除并广播 resolved，失效返回 `QUESTION_NOT_FOUND`。手机中途掉线时 timed 交还桌面 `next()`，超时后宿主返回 pending 不阻塞本轮。
  - `answer()` 规范化选项：`canonicalOptionLabel` 去掉 `(Recommended)/(推荐)` 后缀；原始/去后缀标签都接受，统一输出 canonical；单选 custom 清空 selected；多选保留；空答案=跳过；`(Recommended)` 唯一选项不会再被过滤掉。
- **HostBridge**：新增 `answerContinuedQuestion(sessionId, callId, answer)` → `ctx.userQuestions.answer(agent, callId, {answers})`；`BAD_ANSWER`→400、`REPLY_QUEUED`→409、其余错误映射；agent 由 `_agentFor`（`agents.get` / `resolveAgent`）取得。未接入 projection 的 continued 列表同步（见边界）。
- **Gateway 公开面**：`publicSession` 增加 `pendingQuestionCount`；`QuestionBroker` 的 `onChanged` → `scheduleSessionsBroadcast()`，提问/回答后会话列表刷新计数；`POST …/answer` 改为 `await` 异步 answer。
- **iOS**：
  - `Session.pendingQuestionCount` + `pendingCount` 求和 + `pendingQuestionOnly`；`AppState+Questions.syncPendingQuestionCounts()` 在 upsert/remove/refresh/snapshot/loadSession/mergeSessionFrame 同步所有会话计数；`HomeView` / `GroupsDrawer` 显示「等待回答」/对应图标；`TimelineView` 顶栏状态、状态点与回底浮钮计入当前问题。
  - `QuestionCard`：推荐后缀去后缀显示 + 「推荐」标签；提交时 `canonicalLabel` 去后缀；每題 `question.skip.<id>` 跳过/恢复（空 selected 无 custom）；无选项时占位「输入你的答案」；`state='continued'` 显示「已继续工作，仍可回答」（`question.continued`）；选项 + custom、多选 + custom 语义与宿主一致。
  - `RootView`：`unattendedQuestion`（`phase == .main`，不在当前聊天时间线卡片场景时取第一个未收起 pending）→ 顶部 `questionAlertLayer`（`question.alert.open` / `question.alert.dismiss`）：显示会话名 + 问题，一键 `openSession` 返回作答；可暂收起该 qid；回答或 resolve 后自动消失。主页活跃卡/抽屉显示等待回答数量。
- **测试**：网关 **97** 项（+5：推荐后缀/多选/单选 custom；离线 pending + snapshot + 迟答 + 桌面对话框竞速；桌面先答；在线宽限 + 断线交接；timed continued + RPC）；mock 首选项改为 `核心修复 (Recommended)` 驱动端到端规范化。iOS 单测 38；UI **30** 条（test19 扩展跳过与推荐后缀，test30 全局提醒/重进/仅自定义文本作答与提醒消失）。真实宿主离线探针证据见 `verification/ios-fixes-0.4.20/`。
- **边界**：未接入 `userQuestions` projection 的 active/continued 列表同步——timed 提问若在**无手机在线**时直接交给桌面并在桌面超时，手机不会自动看到该 continued；已连接手机触发的 timed 超时仍保留。桌面兜底卡片若被手机抢答，桌面本地卡片可能残留至本轮结束/手动关闭；尚无真机 APNs。

### 4.7 错误处理与登出
- 统一错误映射：`APIError`（`transport` / `http(status, code, message)` / `decoding` / `unauthorized`）经 `errorText(_:action:)` 转为用户可读中文。
- 401 集中处理：REST 调用捕获 `APIError.unauthorized` 时 `signOut(toPairing: true)`；`handleUnauthorizedIfNeeded` 提供通用入口。
- `signOut` 顺序：`stream.stop()` → `store.clear()` → `api.update(host: "", token: nil)`（显式清空令牌）→ `resetAllState()`（取消后台任务与 Toast、清空全部会话/通道/设备/瞬时标志）→ `phase = .pairing` → 可选红色 Toast。
- 传输失败不登出：列表/元数据刷新失败仅记录 `listError` 或静默，由 WS 重连与 failover 恢复。

### 4.18 任务完成通知修复：前台 / 跨会话 / 重连补投（0.4.21）

- **根因**：0.4.20 及以前的 `notifyTurnFinished` 在 `UIApplication.shared.applicationState == .active` 时直接 return，`willPresent` 前台返回 `[]`；WebSocket `event` 帧又只接受 `sid == sessionId`，所以用户在 App 内、其它 tab / 其它会话 / 主页时，或任务在后台被挂起期间完成，都不会有完成通知。
- **网关（0.4.21）**：`_handleBridgeEvent` 在任意会话 `turn/end (reason.kind == completed)` 生成稳定完成记录 `{id: "<sessionId>:<seq>", sessionId, sessionTitle, detail（最后一条 assistant 文本，最多 600 字）, at, seq}`；内存保留最近 50 条。向所有在线客户端广播**全局 `task_finished`** 帧（`scope: all`，不要求订阅）；`snapshot.completions` 与 `GET /mobile-api/v1/notifications/completions?since=<ms>`（设备令牌）提供重连 / 后台补投。新增测试：未订阅客户端仍收到 `task_finished`、快照/REST 可补投、`since` 过滤、未授权 401（网关 97→98）。
- **iOS 通知**：`notifyTurnFinished` 移除前台抑制并增加 `completionId` 去重；`willPresent` 对 `kind == "finished"` 始终返回 `[.banner, .sound, .list]`（审批/提问保持前台卡片优先）。`AppState+WebSocket` 的当前会话 `turn/end` 也改用同一个 `TaskCompletionNotice(id: "<sid>:<seq>")`，与全局帧互斥去重；新增 `case "task_finished"` 与 snapshot `completions` 消费。
- **持久去重账本**：`CompletionNoticeLedger`（`TaskCompletionNotice.swift`，UserDefaults key `dsh.notifications.completion.initialized.v1` / `...seen.v1`，最多保留 200 个 id）。首次 **bulk** 观察（初始快照/首次后台补投）只建立基线，历史完成不补发；之后未见过的完成才通知；与首快照竞速的 live 完成直接通知。相同 id 无论从本地事件、全局帧、重连快照、REST 还是后台刷新到达，只通知一次。
- **后台路径**：`UIBackgroundModes: fetch` + `BGTaskSchedulerPermittedIdentifiers: com.adriansunny.dshmobile.refresh`；`DshMobileApp` `.backgroundTask(.appRefresh(...))` → `AppState.performBackgroundNotificationRefresh()`（`refreshSessions()` + `/notifications/completions` + 若仍有 running/pending 则再排下一次）。进入后台时调用 `beginBackgroundTask`（`NotificationBackgroundGrace`，约 30 秒）让 WebSocket 有机会撑过短任务；回前台 `onForeground()` 后也调用 REST 补投。**边界**：无 APNs 密钥/中继；App 被 iOS 完全挂起后 `BGAppRefresh` 时机由系统决定（不保证即时），真正远程唤醒仍需 APNs。
- **测试**：`CompletionNoticeTests` 4 条（首次 bulk 基线、首 live 不丢、持久化/上限、网关 payload 解码；单测 38→42）；新增 UI `test31_taskCompletionNotificationDeliveredWhenEnabled`（`-uitest-notify-capture` 捕获会投递的通知，断言任务完成后只生成一条 `任务完成 · 你好`，`-uitest-notify-authorized`；UI 30→31）；回归 test01/17/19/21/22/30/31。真实宿主 0.4.21 探针（未订阅会话的 WS）收到 `task_finished`，`snapshot.completions` 与 REST `since` 验证通过；证据见 `verification/ios-fixes-0.4.21/`。

### 4.19 iPad 尺寸适配（0.4.22；0.4.24 已改为全宽自适应，见 4.21）

- **策略**：iPhone 布局逐像素保持原样（所有 `maxWidth` 常量都大于 iPhone 宽度）；iPad 上采用居中的阅读列 + 悬浮底栏 Dock，而不是把手机卡片横向拉满 1032/1376pt。`PadLayout`（`DshMobile/App/PadLayout.swift`）集中定义常量，`UIDevice.current.userInterfaceIdiom == .pad` 判定；Split View / Stage Manager 窄窗宽度小于列宽时自动回退全宽，无需额外分支。
- **列宽**：主页 / 时间线 / 定时任务 `820pt`（`HomeView` 根 VStack `.frame(maxWidth:)`；`TimelineView` 的 `GeometryReader` 内整列 `min(outer.size.width, 820)` 居中，顶栏、时间线、回底浮钮、输入区一起收窄；`SchedulesView` 根 VStack）；设置 `760pt`（`SettingsView` 根 ZStack）；配对 `620pt`、离线 `560pt`、启动 `480pt`；`ResultViewer` / `JobsView` `900pt`、`FileViewer` `1100pt`（`NavigationStack` 根）。
- **底栏**：`BottomBanner` 抽出 `tabItems`；iPhone 保持原全宽底栏 + 底部安全区背景；iPad 为居中 **560pt** 胶囊 Dock（圆角 26、hairline、阴影、左右 20pt / 底部 10pt 留白），三个 tab 不再各占约 335pt 宽。`toastBottomPadding` 沿用，iPad 上 toast 仍位于 composer / dock 上方。
- **抽屉 / 浮层**：`GroupsDrawer` 宽 `min(max(screen*0.86, 280), iPad ? 390 : 350)`；全局问题提醒 `maxWidth 600`、Toast / 定时提醒 `maxWidth 620` 居中；`SettingsView` 设备行在 iPad 显示「这台设备」+ `ipad` 图标（新增英文 `This device`）。
- **未改**：网关无改动保持 0.4.21；数据流 / 通知 / 手势逻辑不变；`.sheet` 在 iPad 由系统以居中 form sheet 呈现（沿用既有 detents）。iPad 上系统的“手机”文案（配对页/权限说明）本轮未逐条改写，仅设置设备入口做了设备中性化。
- **测试**：新增 `test32_ipadAdaptiveLayout`（`XCTSkipUnless(idiom == .pad)`，UI 31→32，仅 iPad 运行）：配对页居中；主页输入列宽 ≤800、左右留白；底部 Dock 宽度 <620 且居中；发送一轮后时间线输入区居中、顶栏左缘留白、Dock tab 宽 <260；定时任务行居中；设置行宽 <740；旋转横屏后设置列仍居中且宽 <740；分组抽屉关闭按钮右缘 <430（宽 ≤390）。截图见 `verification/ios-fixes-0.4.22/screenshots/`（45a–45g，含竖/横屏）。iPad 模拟器（13-inch M4）上 `test32` 通过；iPad 测试结束 xcodebuild 可能触发 `simctl diagnose`（约 10 分钟），属模拟器诊断而非 App 卡死。
- **已知边界**：`UIScreen.main.bounds` 仍用于 `GroupsDrawer` 宽度与键盘高度（iPhone 原有逻辑）；iPad 分屏窗口下键盘避让沿用现有 `keyboardOverlap` 机制，未在 Split View 中单独实测。iPad 端尚无专用横屏双栏 / Sidebar 布局（本轮为尺寸与留白适配，不改导航结构）。


### 4.20 回答里的本地文件链接、内嵌图片与 inline code 文件提及（0.4.23）

- **问题**：模型答复里的本地 Markdown 链接（`[报告](</Users/.../报告.md>)`）原先只有 AttributedString 的 `.link` 蓝色属性，没有 `OpenURLAction` 路由，App 也不知道如何把路径交给查看器；`![图表](<...png>)` 只显示 alt 文本；dsh 会当作可点产物提及的 inline code（`` `report.md` ``）只是普通代码。
- **解析（`DshMobile/App/MarkdownFileLinks.swift`）**：`MarkdownFileLinkParser` 对齐 dsh `parseFileLink` 的核心语义——绝对 / 相对路径、angle bracket 包裹（路径含空格 / 中文）、percent decode、`file://`、`#L24-L30` 与 `:24-30` 行号后缀（打开前剥离，当前不自动滚动到行）；HTTP(S) / mailto 等其他 scheme 一律不进本地链路，交回系统。`splitInline` 提取 `![alt](destination)`，支持可选标题与 `[![alt](image)](destination)` 包裹；转义 `\!` 与不完整图片不误判。inline code 采用「`workspaceChanges` + `timeline.files` 的路径/basename 词表」优先，再加保守路径/扩展名启发（`report.md`、`src/config.js`、`adaptive_box_v2.py` 可点；`0.4.23`、`basis_dom_chg_5d`、中文短语不误伤）。
- **点击路由**：`RootView` 注入 `openMarkdownFile`（`AppState.openMarkdownFile` → `openRoute(.file(path))`，直接复用 `FileViewer` 的文本 / Markdown / CSV / 图片 / PDF / HTML / 音视频 / 二进制 / 上限与分享能力）；`InlineMarkdown` 用 `OpenURLAction` 拦截本地链接并返回 `.handled`，其他 URL 返回 `.systemAction`；inline code 文件 token 通过自定义 `dshfile://open?path=…&line=…` 链接携带路径与行号，由同一解析器转回 `MarkdownLocalLink`。`ProcessView` 推理、`QuestionCard`、`FileViewer` Markdown 预览等所有复用 `MarkdownText` 的位置同步受益。
- **内嵌图片（`DshMobile/Views/MarkdownInlineImage.swift`）**：使用带鉴权的 `/files/raw`——先 `fileStat` 预查 `PreviewLimits.imageBytes`，再 `fileRawDownload(maxBytes:)` + `ImageDownsampler.decode(maxPixel: 1600)`，`MarkdownImageCache` 内存缓存 40 张（key `sessionId|path`）；正文显示缩略卡（图片 + alt/说明 + 查看大图），点按打开同一个 `FileViewer` 图片查看器（双指缩放 / 分享）。加载中 / 超上限 / 失败分别显示占位并可点按原文件；HTTP(S) 图片用 `AsyncImage`，点按交系统浏览器。`ImageDownsampler` 复用 FileViewer 的解码器，不新增依赖。
- **附带修复**：`FileContentView` 与 `DiffView` 的 `.toolbarColorScheme(.dark, for: .navigationBar)` 在默认浅色主题下让标题与操作图标白字不可见；改为 `Palette.isDark ? .dark : .light`，正好覆盖从回答链接进入的代码 / 图片查看页。
- **测试**：`MarkdownFileLinkTests` 6 条（绝对/编码/相对/行号/外链、inline code 词表与启发、图片拆分 / linked image、dshfile roundtrip；单测 42→48）；新增 UI `test33_markdownFileLinksAndImages`（mock `seed-turns` 的 `lastAnswer` 夹具：内嵌图片卡 → `file.image` → 返回；Markdown 链接 → demo.swift；`#L3-L5` 链接；inline code 文件 token；UI 32→33，iPhone 模拟器通过）。运行时代码网关无改动；仅 `mock/mock-bridge.js` / `mock/server.js` 的 seed 接口增加仅测试用 `lastAnswer` 参数（网关 `npm test` 98 通过，版本保持 0.4.21）。真实宿主 0.4.21 只读探针确认会话 d80f 里的绝对图片路径在网关 fences 内可 stat/raw。
- **边界**：行号仅剥离、不滚动定位；inline code 启发式可能把不存在的文件名当链接，此时 FileViewer 显示明确错误；网关工作区 fences 之外的路径按既有安全策略拒绝；图片缩略为内存缓存不持久化，远程图片走 AsyncImage 系统缓存；Markdown 文件预览中的相对链接/图片仍按会话 cwd 解析（非预览文件所在目录）。

### 4.21 iPad 全宽自适应布局（0.4.24；0.4.25 起内容宽度改为侧边栏之外的剩余区域）

- **问题**：0.4.22 的居中阅读列（主页 / 时间线 / 定时任务 820pt、设置 760pt、配对 620pt、离线 560pt、ResultViewer / Jobs 900pt、FileViewer 1100pt）在 13" iPad 竖屏（1032pt）与横屏（1376pt）两侧各留 100–300pt 空白，浪费屏幕。
- **方案**：`PadLayout` 移除固定列宽常量，新增 `pageMaxWidth = .infinity`。iPad 上主页、时间线、定时任务、设置、ResultViewer / Jobs / FileViewer、配对页与离线页的根容器改为 `.frame(maxWidth: PadLayout.pageMaxWidth)`；`TimelineView` 使用 `outer.size.width`、不再 `min(…, 820)`。页面自身原有的 12–22pt 水平内边距保留，所以内容是「全宽 + 正常边距」而不是贴边。iPhone 的所有旧上限都大于屏宽，因此 iPhone 布局不变。
- **混合控件**：Schedules 的「任务 / 结果」分段条加 `maxWidth: 440` 并左对齐（避免在 13" 横屏拉成整行）；`BottomBanner` 维持 560pt 居中悬浮 Dock；Toast 620 / 全局问题提醒 600 / 启动页 480 / GroupsDrawer 390 保留；其余大块内容（行、卡片、输入区、查看器）随窗口宽度伸缩。
- **响应式**：无方向特判；SwiftUI `maxWidth: .infinity` + `TimelineView` 的 `GeometryReader` 在旋转 / Split View / Stage Manager 改变窗口宽度时自动重排。竖屏 1032pt 的内容区由约 820pt 增到约 1000pt；横屏 1376pt 由约 820pt 增到约 1344pt。
- **测试**：重写 `test32_ipadAdaptiveLayout` 的断言：配对输入 / 主页输入 / 时间线输入 / 设置行 / 定时任务行在竖屏与横屏下都接近窗口全宽（minX < 40，maxX > 宽度−40，宽度 > 85–88%）；保留 Dock 居中与抽屉宽度断言；新增横屏时间线输入与横屏主页输入检查；横屏截图 45f–45i。iPad 13-inch M4 模拟器上 `test32` 通过（44.3s）。
- **未改**：网关、数据流、通知、手势逻辑不变；未新增 iPad 专属 Sidebar / 双栏布局（本轮目标是消除留白并让内容随窗口自适应）。Split View / Stage Manager 由无固定宽度自然适配，本轮未单独 UI 实测。

### 4.22 iPad DSH 风格常驻侧边栏（0.4.25）

- **布局**：`MainView` 在 `PadLayout.isPad` 时改为 `GeometryReader → HStack(spacing: 0) { PadSidebarView.frame(width:) ; padContent }`。`padContent` 的 `ZStack` 同时承载 `tabContent` 与 `RouteHost`，所以文件 / 结果 / 设置等路由不再全屏覆盖左栏；iPhone 继续走原 `phoneLayout`（底部 tab、`GroupsDrawer`、全屏 `RouteHost`）。
- **侧边栏组成（`PadSidebarView.swift`）**：从上到下为 fish 品牌行 + host 名 + 收起钮 →「新建会话」 (`plus.bubble`) →「会话任务」(`bubble.left.and.bubble.right`)、「定时任务」(`clock`) → 会话区（搜索、分组折叠、会话行）→ 底部「设置」(`gearshape`)。图标对齐 DSH 桌面：`IconNewChatOutlineMedium` / `IconClockOutlineRegular` / `IconSettingsOutlineMedium` / `IconPanelLeftOutlineRegular` 分别映射到 `plus.bubble` / `clock` / `gearshape` / `sidebar.left`；品牌用 `fish.fill`。
- **固定打开 + 导航**：点击会话仅 `app.openSession(id)`（并设 `mainTab = .chat`），不关闭侧边栏、不使用 `showGroups`；点击三个入口调用 `selectTab`（清 `route/routeStack`、`settingsSubpage`，切 `mainTab`）；「新建会话」清当前会话回 Home。列表沿用 `WorkspaceGrouping.groups`（工作区账本 / 未分组、隐藏归档与空白会话），默认展开全部工作区并支持逐个折叠；本地搜索过滤标题、工作区名/路径与 cwd。
- **宽度与持久化**：`PadLayout` 新增 `sidebarDefaultWidth 280`、`sidebarMinWidth 264`、`sidebarMaxWidth 420`、`sidebarRailWidth 56`、`sidebarMinMainWidth 360`；`@AppStorage("dsh.pad.sidebar.width")` / `...collapsed`，`-uitest-reset` 清这两个 key。`PadSidebarResizeHandle` 覆盖在右边界 12pt 命中区，`DragGesture` 以拖动起始宽度 + translation 实时 clamp 264–420；hover/drag 时高亮 2pt 线；VoiceOver 支持 increment/decrement ±24pt。窄 Split View 下上限自动收缩至 window−360，低于 264 时保底 264。
- **收起态**：`sidebar.left` 收起为 56pt 图标轨道（展开 / 新建会话 / 会话任务 / 定时任务 / 设置，均为 36×36 同址 `pad.sidebar.*` 标识）；展开恢复拖拽前宽度。`PadLayout.tabDockMaxWidth` 与 iPad 悬浮 Dock 删除，`BottomBanner` 只服务 iPhone。
- **iPad 主页 / 顶栏**：主页在 iPad 上隐藏 `searchBar` 与 `recentSection`，新增居中的「从左侧选择会话，或直接输入开始新会话」引导（`padWelcome`）；`activeSection` 与有归档时的 `archivedSection` 仍保留。主页隐藏 `home.groups` / `home.settings`，时间线隐藏 `groups.open` 与 `timeline.newSession`（保留 `timeline.sessionSettings` 菜单）；iPhone 分支完全保留原按钮与布局。
- **交互收口**：iPad 不再挂载 `EdgeSwipeNavigation`（左缘现在属于侧边栏，导航由三个侧边栏入口承担；iPhone 仍保留边缘左右滑动）。
- **测试**：重写 `test32_ipadAdaptiveLayout`（iPad-only）：先 `seed-turns` 两条会话；断言无 `tab.*`、侧边栏三个入口 / 新建会话 / resizer / 默认 280pt；点击会话甲、乙后侧边栏仍固定并高亮，当前主内容占 `window−sidebar`；从侧边栏进定时任务 / 设置；收起 rail、展开恢复原宽；拖拽边界线增宽并验证 clamp 与主内容重排；横屏保留宽度、时间线 / 新建会话 / 主页仍在剩余区域内。截图 47a–47j（见 `verification/ios-ipad-dsh-sidebar-0.4.25/`）。iPhone 回归 test01 / test29 / test33 仍通过。
- **未改 / 边界**：网关、数据流、通知、iPhone 布局不变；iPad 侧边栏会话行本轮未加右键/长按 rename/archive 菜单（仍在时间线 `timeline.sessionSettings` 菜单操作）；搜索是本地过滤当前已加载会话标题 / 工作区 / cwd，不复用会改写 `app.sessions` 的宿主全文搜索；Split View 仅按宽度 clamp，未单独 UI 实测。

### 4.23 文件返回直达会话 + Photos 风格全屏图片预览（0.4.26）

- **返回栈问题**：`FileViewer(initialPath:)` 由会话内 file route 创建时，NavigationStack 根仍是带 tab 的文件浏览器（「工作区文件」），`FileContentView` 是 push 上去的 destination；系统返回先 pop 回根，于是要再点 `viewer.back` 才回会话。修复：`FileViewer` 保存 `initialPath`，向 `FileContentView` 传 `directEntry`（`initialPath != nil && navPath.count == 1`）；`FileContentView` 在 directEntry 时 `.navigationBarBackButtonHidden(true)` 并添加 `.topBarLeading` 的 `file.back` 按钮，动作 `app.closeRoute()` 直接把 route 关掉回会话。文件浏览器列表打开的文件 `initialPath == nil`，仍保留系统返回 → 文件列表；`viewer.back` 行为不变。
- **全屏图片查看器（新 `PhotoViewer.swift`）**：`PhotoViewerScreen` 用 `.fullScreenCover` 呈现（覆盖整个 window，包括 iPad 侧边栏、状态栏；`.statusBarHidden(true)` + `.persistentSystemOverlays(.hidden)`）。`ZoomablePhotoView` 是 UIKit `UIScrollView`（min 1× / max 5×，`viewForZooming` = aspect-fit `UIImageView`），提供双指缩放、放大后拖动平移、双击在 1× 与 2.5× 间切换；轻点切换 chrome；顶部 `photo.close`、文件名/路径、`photo.share`（临时文件 + `ActivityView`）；底部提示；`accessibilityValue` 暴露缩放百分比供测试/读屏。
- **进入/退出路径**：`FileContentView` 图片页不再用 `UIScreen.width` 固定宽度 / 嵌套 ScrollView / MagnificationGesture；改为按可用宽高 aspect-fit 的 `file.image` Button，点按 `showPhotoViewer = true`。从会话直接打开图片（`directEntry`）在 `load()` 成功 `.image` 后自动弹出全屏（220ms settle）；全屏关闭 `closePhotoViewer()` 时若 directEntry 直接 `app.closeRoute()`，一步回会话。从文件浏览器进入的图片：`file.image` 点按全屏，`photo.close` 回到文件详情，`file.back`/系统返回回文件列表。
- **测试**：`test33` 更新：内嵌图片 tap → `photo.image` 铺满窗口（宽 ≥95%、高 ≥90%）、`photo.close`/`photo.share`/路径存在、初始 value 100%；双击后 value 非 100% 并截图；关闭 → `composer.input` 且 `viewer.back`/`file.back` 均不存在；代码链接 / 行号 / inline code → 有 `file.back`、无 `viewer.back`，点击后直达 composer。`test01` 结果文件 chip 同样改为 `file.back` 直达会话（不再 `07b-file-tree`）。`test06` 增加文件浏览器图片 → 全屏 → 关闭回 `file.image`。iPad `test33`（带侧边栏）与 iPhone `test33`、`test01`、`test06` 通过；`test32`/unit 回归见 0.4.26 验证目录。
- **边界**：全屏查看器当前单图（无左右滑动画廊）；分享用原始字节临时文件；缩放/双击/平移以 UIScrollView 默认行为为准；iPad 侧边栏在 fullScreenCover 下被完整覆盖，关闭后回到原页面。无网关改动。

### 4.24 会话图片直达全屏（0.4.27）

- **问题**：0.4.26 的直开全屏是在 `FileContentView` 里等图片加载后再弹 `fullScreenCover`；从会话点击图片时仍会先 push `FileViewer` 文件区，加载完再弹一次全屏，出现「文件区 → 全屏」双跳转与两次转场。
- **方案**：新增 `AppState.photoPreview: PhotoPreviewRequest?`（`sessionId` / `path` / `title` / UUID）与 `openPhotoPreview` / `closePhotoPreview`，并在 `RootView` 顶层挂 `.fullScreenCover(item: $app.photoPreview)`。会话图片不再改 `route` / `navPath`，不创建 `FileViewer`。
- **入口拦截**：`AppState.openMarkdownFile`（内嵌图片和 Markdown 本地图片链接共用）对 `PhotoPreviewPolicy.canPreview(path)`（`PathUtil.isImage(path) && ext != "svg"`，对齐 FileContentView 图片分支）直接 `openPhotoPreview`；`TimelineCards.chipButton` 对图片 `FileChip` 同样走直接预览；非图片路径仍 `openRoute(.file)`。`PhotoPreviewRequest` / `PhotoPreviewPolicy` 与 loader 均在 `PhotoViewer.swift`。
- **`PhotoPreviewViewer`**：全屏黑底加载页（`photo.loading`、下载进度、`photo.close` 取消）→ `fileStat` 大小预检 → `fileRawDownload(maxBytes: PreviewLimits.imageBytes)` → `ImageDownsampler.decode` → 直接显示同一个 `PhotoViewerScreen`（1–5× 捏合、双击 2.5×、平移、轻点 chrome、分享不变）。超大图显示上限提示 + `photo.openFile`（关闭预览后 `openRoute(.file)` 进入 FileViewer 限额 / 分享页）；加载失败提供 `photo.retry` / `photo.dismiss`。`.task(id:)` 随 request / attempt 重载；关闭时 `photoPreview = nil`，会话页面保持原状。
- **兼容路径**：`FileContentView` 的 0.4.26 directEntry 自动全屏保留为 fallback（当前会话入口不再产生直开 `.file(image)` 路由）；文件浏览器路径继续在 FileContentView 图片页点 `file.image` → 全屏 → 关闭回文件详情。`FileContentView` 中代码 / Markdown 文件的 `file.back` 直达会话行为不变。
- **测试**：test33 在点击内嵌图片后立即断言 `viewer.back` 与 `file.image` 均不存在（证明没有先进入文件区），随后才等待 `photo.image` 并验证铺满窗口 / 100% / 双击放大 / 关闭直达 composer；`test01` / `test06` / iPad `test33` / iPad `test32` / 单测 48 均通过。
- **边界**：仍是单图预览（无左右滑动画廊）；全屏加载页短暂黑底 + 进度（不再有文件区中转）；网关无改动。

## 5. 目录结构

```
DshMobile/
├── App/            入口、设置、主题、组件、Markdown、英文文案
├── Models/         Codable 模型、JSONValue、通道状态
├── Networking/     APIClient、StreamClient、LanDiscovery、FileDownload、KeychainStore
├── State/          AppState（核心 + 领域扩展 7 个文件）、TimelineBuilder
├── Views/          页面与展示组件（含 ProcessView 紧凑过程条与过程小窗）
├── Assets.xcassets / Info.plist / PrivacyInfo.xcprivacy / *.lproj
DshMobileUITests/   端到端 XCUITest 验收
tools/app-icon/     App 图标三态 SVG 源稿
project.yml         XcodeGen 工程定义（版本号、权限文案、URL Scheme）
```

## 6. 扩展指南

- **新增会话动作**：REST 方法加到 `APIClient`，动作方法放到 `AppState+Sessions`，沿用 `do/catch` 模板（401 → `signOut`，其它 → `toast("xxx失败 · \(errorText)")`）。
- **新增 WS 帧类型**：在 `handleFrame` 的 `switch` 增加分支；若产生事件，先过 `TimelineBuilder.isRenderableEvent` 再 `appendEvent`；需要展示的新内容类型在 `TimelineItem` 增加 case，并在 `TimelineCards` / `TimelineView` 补齐渲染与 `id`。
- **新增候选地址来源**：只改 `orderedCandidates(extra:)` 或配对时的 `endpoints` 合并逻辑，保持 `normalizeCandidates` 的秩排序。
- **新增页面**：作为 `AppRoute` case 接入 `RouteHost`，或作为 `MainTab` 接入底部 banner；全屏二级页使用 `openRoute/closeRoute`。
- **新增内部状态**：必须加到 `AppState.swift` 的存储区，并在 `resetAllState()` 中复位；对外只暴露只读派生属性。
- **版本升级**：同步 `project.yml`（两处版本与 build）、`Info.plist`（生成）、`APIClient` User-Agent、`AppState+Connection` 的 `appVersion`、`SettingsView` 版本文案与两份 README。

## 7. 测试策略

- **单元测试（`DshMobileTests`）**：48 条（0.4.23 新增 `MarkdownFileLinkTests` 6 条：链接/行号/外链、inline code 词表与启发、图片拆分与 linked image、dshfile URL roundtrip；0.4.21 新增 `CompletionNoticeTests` 4 条）。`WorkspaceGroupingTests` 7；`StepGroupSummaryTests` 6；`PermissionPresetTests` 3（0.4.10）；`SettingsPreferencesTests` 3（0.4.11 system 主题解析、dsh enum 值；0.4.14 通知类型独立持久化）；`MarkdownParserTests` 4（0.4.13 表格/转义竖线/任务清单/围栏与有序列表）；`SwipeNavigationTests` 3（0.4.16 边缘滑动）；`TimelineBuilderGroupingTests` 12（阶段回复收纳为单过程 note、真实 `llm/retry` 两 attempt 聚合与顺序、取消重试、计时/turn-start→turn-end、live 占位、最多 3 个关键步骤、工具结果与正常完成轮 divider 移除、停止/错误分隔线、阶段回复带 tool-call 时不闪现为 live assistant、stale streaming 去重、中途排队输入时过程保持 running 到 turn 结束）。
- **XCUITest 验收（`DshMobileUITests/AcceptanceTests`）**：依赖 mock 网关与 `-uitest-*` 启动参数，覆盖配对、首页最近会话、发送/插话/排队/停止、审批与 dsh 权限预设切换、模型切换、分组抽屉、文件预览与上限、媒体播放、离线回滚等 33 条端到端用例（test32 仅 iPad 运行）（其中 test14 为可选真实宿主用例，默认 XCTSkip，设 DSH_UITEST_LIVE=1 运行；test15 覆盖 0.4.11 紧凑过程条、类别过滤/全部过程小窗、阶段回复与思考收纳、0.4.12 默认收起的 turn changes 与会话面板；test16 覆盖 0.4.10 权限目录/风险确认/宿主切换实时同步；test17 覆盖 0.4.11 会话与交互设置、默认权限风险确认、默认模型/主页跟随、实时过程条与排队发送，并在结尾恢复 mock 默认值；test18 覆盖 0.4.12 整轮历史分页、加载更早与答复全宽排版；test19 覆盖 0.4.13 Markdown 表格/任务清单、附件/语音、交互式 ask_user_question 与顶栏去权限入口；test20 覆盖 0.4.13 手机新建/编辑/删除定时任务；test21 覆盖 0.4.14 消息通知状态/打开按钮/三类开关与主页摘要；test22 覆盖 0.4.14 定时任务触发后的 scheduled_task 提醒；test23 覆盖 0.4.15 插件禁用/启用/预检/安装与默认启用；test24 覆盖 0.4.15 定时任务「任务/结果」横条切换、历史结果与点按打开运行会话；test25 覆盖 0.4.16 边缘左右滑动切换主 tab 与逐级返回；test26 覆盖 0.4.16 输入框点击展开、多行输入与底部按钮工具条；test27 覆盖 0.4.17 会话页加号/设置菜单、运行环境、全部产物、置顶/取消置顶与归档返回；test28 覆盖 0.4.18 默认浅色阅读面、复制/朗读/停止/分享操作行与深色可选主题；test29 覆盖 0.4.19 P2 主页/抽屉/定时任务/设置/外观/插件页的全局一致性截图与导航；test19/30 覆盖 0.4.20 推荐标签规范化、跳过、仅补充文本回答、离开会话后的全局问题提醒/一键返回；test31 覆盖 0.4.21 开启任务结果通知后完成时只生成一条本地通知；test32 覆盖 0.4.25 iPad DSH 风格常驻侧边栏、会话固定打开、拖拽边界线（264–420）、rail 收起与横竖屏；test33 覆盖 0.4.23 回答内嵌图片、Markdown 本地文件链接（含 #L 行号）与 inline code 文件提及打开 App 内查看器，并在 0.4.26 覆盖从会话打开文件 / 图片后一步回会话及 Photos 风格全屏查看器（窗口占满、双击缩放），0.4.27 起断言点击会话图片不出现文件区（`viewer.back`/`file.image` 不存在）而直接进入 `photo.image` 全屏）。`expandLastStep()` 现在点最新 `timeline.steps` 状态条，打开底部小窗后点 `step.*` 行；需要操作底层时间线/顶栏前调用 `closeProcessSheet()`。
- **确定性开关**：`-uitest-static` 关闭通道周期监控与部分动画/自动 Toast，避免测试竞态；`-uitest-preview-limit-kb` 等参数用于边界用例。
- **纯逻辑可测性**：`TimelineBuilder`、`WorkspaceGrouping`、`StepGroupSummary`、`ProcessPresentation`、`AppState` 的候选排序/归一化/通道分组的静态函数均为无副作用纯函数，`DshMobileTests` 单元测试 target 已接入（0.4.9 起覆盖分组与标题派生；0.4.10 起覆盖权限预设标签映射与目录解码；0.4.11 起覆盖重试/计时/实时流抑制与主题解析）。

---

## English Summary

**Layers.** SwiftUI `Views` read `@Published` state and call action methods on a single `@MainActor AppState`; they never touch networking directly. `State` owns all runtime state and orchestration, split across focused extensions: core storage/derived state/lifecycle (`AppState.swift`), connection & channel failover (`AppState+Connection`), WebSocket frame reduction (`AppState+WebSocket`), sessions/composer/approvals (`AppState+Sessions`), pairing (`AppState+Pairing`), schedules (`AppState+Schedules`), and devices (`AppState+Devices`). `TimelineBuilder` is a pure function turning events, approvals, streaming buffers and diffs into `[TimelineItem]` with key-step folding. `Networking` (`APIClient` REST, `StreamClient` WebSocket, `LanDiscovery`, `FileDownload`, `KeychainStore`) and `Models` have no dependency on `State`.

**Data flow.** Frames advance a monotonic `lastFrameSeq` (used as reconnect cursor) and are reduced into state: snapshots are merged as server truth, events are filtered for host-injected context and deduplicated by `seq`, streaming chunks fill text/reasoning buffers, approvals update pending/resolved maps and per-session counts, and `resync` reloads the current session. REST pages supply bootstrap data and older-event pagination.

**Connection.** Candidates are ranked LAN HTTP → Tailscale HTTPS → other → loopback with per-kind probe timeouts. A 12-second foreground monitor probes LAN/Tailscale/loopback, reports results to the gateway, and hot-switches to the best reachable host; WebSocket reconnect backoff triggers background failover probing. 401/4001 closes sign out immediately.

**Errors.** `APIError` maps to localized messages; any 401 signs out through `signOut`, which stops the stream, clears Keychain, explicitly clears the API token, resets every transient flag and returns to pairing.

**Testing.** End-to-end XCUITests run against a mock gateway with deterministic flags; pure builder/ranking helpers are structured to be unit-testable in isolation.
