# dsh mobile iOS — 架构设计（v0.4.10）

> English summary at the end. 配套文档：仓库根目录 `dsh-mobile-ios-plan.md`（产品与交互方案）、`../dsh-mobile-gateway/README.md`（网关协议）。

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
- `AppSettings.swift`：外观（浅色/深色/跟随系统）、语言（中/英/跟随系统）、字号（小/中/大）；`revision` 变化触发整棵视图树重建，使 `L10n.t/f` 与 `Font.dshScaled` 即时生效。
- `Theme.swift`：语义色板 `Palette`（浅色对齐 dsh 风格）、字体缩放、`AppMotion`（`-uitest-static` 下关闭动画）。
- `LocalizationEnglish.swift`：英文文案映射表；`Components.swift` / `MarkdownText.swift`：通用组件与 Markdown 渲染。

### 3.2 `DshMobile/Models/`
- `Models.swift`：`Session`、`SessionDetail`、`SessionEvent`、`Approval`、`ResolvedApproval`、`Me`、`HostInfo`、`ModelCatalog`、`ScheduleEntry`、`DeviceInfo` 等 `Codable` 模型。`Workspace.sessionIds` 对应 dsh 工作区的权威归属账本（网关 0.4.8+）。
- `WorkspaceGrouping.swift`：纯函数分组，对齐 dsh `client-ui-workspace/src/client/tree.ts` 的 `groupByWorkspace`：每个工作区按其 `sessionIds` 取成员，不在任何账本中的可见会话汇入末尾唯一的「未分组」；**不按 cwd 猜归属**；归档隐藏、blank「新会话」仅当前选中项可见；组内按更新时间倒序（dsh 默认 `updated`），工作区保持 host 顺序。旧网关无 `sessionIds` 时退回用 `Session.workspaceId`（同样来自 dsh 账本）。
- `PermissionPresets.swift`：dsh 权限预设模型（`PermissionPresetOption` / `PermissionCatalog` / `PermissionPresetResponse`）与 `PermissionPresetDisplay`（对齐 `dsh client-ui-permission-presets`：内置 value → 仅可查看 / 工作区内修改 / 完全权限 / 自动审查 EXP；宿主自定义 name 优先；kebab-case → Title Case；`auto` 始终显示实验标签）。
- `WorkspaceChanges.swift`：dsh `workspace/changes` 的本轮改动模型（`WorkspaceChangesSummary` / `WorkspaceChangedFile` / `WorkspaceFileDiff`）；`WorkspaceFileDiff.unifiedPatch` 把宿主 hunks 还原为既有 `DiffView` 使用的 unified diff。
- `StepGroupSummary.swift`：对齐 dsh `process-activity.ts` / `step-process.ts` 的工具活动分类、计数排名与「已读取文件并执行了命令」式标题合成（含实时「正在…」文案）。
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
| `TimelineBuilder.swift` | 纯函数时间线：事件 → `[TimelineItem]`；系统提示剥离与用户消息可见性过滤；关键步骤按 dsh process-group 语义在阶段回复处切分为多个 `.steps` 组（思考/工具/中间说明在组内，最终回答与待审批工具保持外露）；按事件 `seq` 插入 `.turnChanges` 本轮改动卡片 | `build(...)`、`isRenderableEvent(_:)` |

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

### 4.7 错误处理与登出
- 统一错误映射：`APIError`（`transport` / `http(status, code, message)` / `decoding` / `unauthorized`）经 `errorText(_:action:)` 转为用户可读中文。
- 401 集中处理：REST 调用捕获 `APIError.unauthorized` 时 `signOut(toPairing: true)`；`handleUnauthorizedIfNeeded` 提供通用入口。
- `signOut` 顺序：`stream.stop()` → `store.clear()` → `api.update(host: "", token: nil)`（显式清空令牌）→ `resetAllState()`（取消后台任务与 Toast、清空全部会话/通道/设备/瞬时标志）→ `phase = .pairing` → 可选红色 Toast。
- 传输失败不登出：列表/元数据刷新失败仅记录 `listError` 或静默，由 WS 重连与 failover 恢复。

## 5. 目录结构

```
DshMobile/
├── App/            入口、设置、主题、组件、Markdown、英文文案
├── Models/         Codable 模型、JSONValue、通道状态
├── Networking/     APIClient、StreamClient、LanDiscovery、FileDownload、KeychainStore
├── State/          AppState（核心 + 领域扩展 6 个文件）、TimelineBuilder
├── Views/          页面与展示组件（仅依赖 AppState 公开状态与动作）
├── Assets.xcassets / Info.plist / PrivacyInfo.xcprivacy / *.lproj
DshMobileUITests/   端到端 XCUITest 验收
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

- **单元测试（`DshMobileTests`）**：15 条。`WorkspaceGroupingTests` 6 条；`StepGroupSummaryTests` 6 条（工具分类、计数排名、dsh 标题合成、实时标题）；`TimelineBuilderGroupingTests` 3 条（阶段回复断组、`workspace/changes` 卡片按 seq 插入、turn/end 之后宣告仍排在分隔线前）。
- **XCUITest 验收（`DshMobileUITests/AcceptanceTests`）**：依赖 mock 网关与 `-uitest-*` 启动参数，覆盖配对、首页最近会话、发送/插话/停止、审批与 dsh 权限预设切换、模型切换、分组抽屉（含 0.4.8 未分组与 WS 实时改归属）、文件预览与上限、媒体播放、离线回滚等 16 条端到端用例（其中 test14 为可选真实宿主用例，默认 XCTSkip，设 DSH_UITEST_LIVE=1 运行；test15 覆盖 0.4.9 关键步骤分组、本轮改动卡片 diff 与会话面板；test16 覆盖 0.4.10 权限目录/风险确认/宿主切换实时同步）。0.4.9 起关键步骤默认折叠，`expandLastStep()` 会先点最新 `timeline.steps` 组标题。
- **确定性开关**：`-uitest-static` 关闭通道周期监控与部分动画/自动 Toast，避免测试竞态；`-uitest-preview-limit-kb` 等参数用于边界用例。
- **纯逻辑可测性**：`TimelineBuilder`、`WorkspaceGrouping`、`StepGroupSummary`、`AppState` 的候选排序/归一化/通道分组的静态函数均为无副作用纯函数，`DshMobileTests` 单元测试 target 已接入（0.4.9 起覆盖分组与标题派生；0.4.10 起覆盖权限预设标签映射与目录解码）。

---

## English Summary

**Layers.** SwiftUI `Views` read `@Published` state and call action methods on a single `@MainActor AppState`; they never touch networking directly. `State` owns all runtime state and orchestration, split across focused extensions: core storage/derived state/lifecycle (`AppState.swift`), connection & channel failover (`AppState+Connection`), WebSocket frame reduction (`AppState+WebSocket`), sessions/composer/approvals (`AppState+Sessions`), pairing (`AppState+Pairing`), schedules (`AppState+Schedules`), and devices (`AppState+Devices`). `TimelineBuilder` is a pure function turning events, approvals, streaming buffers and diffs into `[TimelineItem]` with key-step folding. `Networking` (`APIClient` REST, `StreamClient` WebSocket, `LanDiscovery`, `FileDownload`, `KeychainStore`) and `Models` have no dependency on `State`.

**Data flow.** Frames advance a monotonic `lastFrameSeq` (used as reconnect cursor) and are reduced into state: snapshots are merged as server truth, events are filtered for host-injected context and deduplicated by `seq`, streaming chunks fill text/reasoning buffers, approvals update pending/resolved maps and per-session counts, and `resync` reloads the current session. REST pages supply bootstrap data and older-event pagination.

**Connection.** Candidates are ranked LAN HTTP → Tailscale HTTPS → other → loopback with per-kind probe timeouts. A 12-second foreground monitor probes LAN/Tailscale/loopback, reports results to the gateway, and hot-switches to the best reachable host; WebSocket reconnect backoff triggers background failover probing. 401/4001 closes sign out immediately.

**Errors.** `APIError` maps to localized messages; any 401 signs out through `signOut`, which stops the stream, clears Keychain, explicitly clears the API token, resets every transient flag and returns to pairing.

**Testing.** End-to-end XCUITests run against a mock gateway with deterministic flags; pure builder/ranking helpers are structured to be unit-testable in isolation.
