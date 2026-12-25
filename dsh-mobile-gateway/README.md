# dsh-mobile-gateway

> **源码已并入 [dsh-mobile-ios](https://github.com/suntxy/dsh-mobile-ios) 主仓库 `dsh-mobile-gateway/`，与 iOS 客户端一起以 [MIT License](LICENSE) 开源。** 本目录是可独立安装进 DSH desktop profile 的 npm 插件包。

DeepSeek Harness 桌面端（Electron App）插件：为 **dsh mobile iOS App** 提供固定回环网关、WebSocket 流、设备配对、内联审批、结果/文件查看与变更 diff，并自动开放两条手机访问通道：**同一 Wi‑Fi 下的局域网直连（Bonjour 自动发现，优先）** 与 **Tailscale HTTPS 远程（自动复用已开放端口，回退）**。0.4.1 起两条通道都会主动自检并把「是否连接成功 + 失败操作提示」同时展示在桌面「设置 → 手机连接」与 iPhone App 设置页，手机前台会周期探测并在局域网与 Tailscale 之间自动热切换（回同一 Wi‑Fi 自动切回局域网，离开自动切 Tailscale，无需重新配对）。附带：

- 桌面端设置页「**设置 → 手机连接**」（`client.js`，原生 slots 面板）
- 移动网页兜底页 `GET /m`（只需浏览器即可完成配对、看会话、审批、发指令、看结果）
- `npm run mock`：不依赖真实 dsh 宿主，用 `mock/mock-bridge.js` 跑完整网关（给 iOS 离线联调 / 契约测试；0.4.3 起 mock 工作区含 `samples/` 示例代码、大图、mp4 与 mp3，用于 iOS 语法高亮与 AVKit 流式播放验收）

## 安装（桌面 App）

```sh
# 1) 从 iOS 主仓库进入网关目录，安装依赖、跑测试并打包（或直接用目录）
cd dsh-mobile-gateway
npm ci
npm test                                  # 97 项网关契约 / 单元 / 通道 / mock 测试
npm pack                                  # -> dsh-mobile-gateway-0.4.20.tgz

# 2) 装进 desktop profile（与桌面 App 共用 ~/.dsh/profiles/desktop）
dsh plugin --profile desktop remove dsh-mobile-gateway   # 升级时先移除旧版
dsh plugin --profile desktop add ./dsh-mobile-gateway-0.4.20.tgz
#    或：桌面 App → 设置 → 插件 → 本地安装 → 选择 tgz / 本目录

# 3) 离线确认 bundle 行已生效
dsh --profile desktop --dump-config | grep -n "dsh-mobile-gateway"

# 4) 重启桌面 App（或设置 → 插件里关开一次），确认监听与健康检查
lsof -nP -iTCP:30800 -sTCP:LISTEN
curl -s http://127.0.0.1:30800/mobile-api/v1/health | head -c 400
```

> 依赖：Node >= 20；`qrcode`（可选，缺失时只是不出二维码图，配对链接 / 6 位码照常）。

## 手机如何连上桌面（0.4 自动通道，无需手动命令）

网关本身仍固定在 `127.0.0.1:30800`；插件启动后会自动维护下面两条通道，并把它们交给桌面面板与手机 App：

1. **局域网直连（同一 Wi‑Fi 优先）**
   - 额外监听 `lanBind`（默认 `0.0.0.0:30800`），地址取自物理网卡（自动排除 `utun*` / `100.64.0.0/10` 等 Tailscale 与其他虚拟网卡）。
   - 通过系统 `dns-sd -R` 在 `_dsh-mobile._tcp.local` 广播实例 `dsh-mobile-<主机名>`，TXT 记录含 `name / version / api / hostId / scheme=http / path=/ / port / ip`。
   - iPhone 配对页的「附近 Mac」会自动发现并填入 `http://<局域网 IP>:30800`；配对成功后 App 记住候选地址（LAN 优先、Tailscale 回退），之后自动选择可用通道。
   - 局域网为明文 HTTP，**仅建议在可信的家庭 / 办公 Wi‑Fi 使用**；公共 Wi‑Fi 开启 AP 隔离时自动回退 Tailscale。

2. **Tailscale 远程（自动复用已开放端口）**
   - 插件读取 `tailscale status --json` 与现有 `tailscale serve status`，复用已经开放的 HTTPS 端口（默认 `443`），把网关挂到 `https://<mac>.<tailnet>.ts.net<servePath>`（默认 `/dsh-mobile`）→ `http://127.0.0.1:30800`。
   - 不执行 `tailscale serve reset`、不新开额外端口；插件停止时只摘掉自己那条 `/dsh-mobile` 挂载。
   - 手机端为公信证书 HTTPS，无需 ATS 例外；离开局域网或 LAN 不可达时 App 自动回退到该地址。

> 手动方式仅作兼容保留（`autoTailscale: false` 时）：`tailscale serve --bg --https=8443 http://127.0.0.1:30800`（不要 `serve reset`），撤销用 `tailscale serve --https=8443 off`。
>
> 配对码只在回环 `POST /mobile-api/v1/pair/begin`（或宿主同源桌面面板）生成；手机端只能凭码 `POST /mobile-api/v1/pair/complete`。`/admin/*` 与 `pair/begin` 对局域网 / Tailscale 客户端一律 403。

3. **通道连通状态与自动切换（0.4.1）**
   - 网关按请求来源把每条连接归类为 `lan` / `tailscale` / `loopback`（`x-forwarded-*`、`tailscale-user-login` 等转发头 → Tailscale；回环地址 → loopback；其余 → 局域网），并把每个设备当前使用的通道写进 `/me` 的 `channels`、`/admin/status` 的 `channels` 与设备列表的 `channel`。
   - 网关每 45s 主动自检一次（`GET <lanOrigin>/health`、`GET <publicOrigin>/health`，启动后 800ms 首检），结合在线 WebSocket 客户端与手机最近 15 分钟内上报的探测结果，聚合出两条通道的状态：`ok`（已连接）/ `ready`（本机就绪、待手机连接）/ `failed`（无法连接）/ `disabled`（已关闭），并附带稳定的 `hintCodes` 与中文 `hints` 操作提示。
   - 手机端在前台每 12s 探测局域网 / Tailscale 候选（`GET /me`），把结果 `POST /mobile-api/v1/channel/report` 上报给网关；当更优通道可达时自动切换并重连 WebSocket：离开家 → 自动切 Tailscale；回到家连上同一 Wi‑Fi → 自动热切回局域网，无需重新配对。
   - 桌面面板「连接通道与地址」卡片与 iPhone 设置页「连接通道」卡片都会展示：局域网 / Tailscale 各自是否连接成功、当前使用哪条通道、手机端检测结果（延迟/错误）、桌面端看到的手机连接与网关自检结果，以及失败时的可操作提示与「重新检测通道」按钮。常见提示码：`lan_disabled`、`lan_no_address`、`lan_local_error`、`lan_selfcheck_failed`、`lan_waiting_phone`、`lan_phone_failed`、`tailscale_disabled`、`tailscale_not_installed`、`tailscale_offline`、`tailscale_channel_error`、`tailscale_selfcheck_failed`、`tailscale_waiting_phone`、`tailscale_phone_failed` 等。

## 配置（`cordis.patch.yml` 行内 `config`）

| 键 | 默认 | 说明 |
|---|---|---|
| `port` / `bind` | `30800` / `127.0.0.1` | 固定回环监听（不占宿主随机端口） |
| `upstream` | `auto` | `auto` = 向 `ctx.webServer.port` 询问官方 origin；或手填 `http://127.0.0.1:<port>` |
| `uiProxy` | `true` | `/ui/*` 反代官方 Web UI（注入桌面会话 cookie） |
| `mobileWeb` | `true` | `/m` 极简移动网页兜底页 |
| `tokenTtlDays` | `0` | `0` = 设备令牌永久直到吊销 |
| `approvalFollowHost` | `true` | 兼容旧审批卡：按权限预设 `approval` 映射出的 ask/auto 开关注入；权限展示本身始终直接读宿主 preset |
| `approvalDelegateOnDisconnect` | `true` | 手机全部断线时把待确认项交还桌面回答者 |
| `approvalFollowHost=false` | — | 连宿主 auto 的会话也向手机要确认（调试用） |
| `autoTailscale` | `true` | 自动检测 Tailscale 并复用已开放的 HTTPS 端口，在 `servePath` 下挂载网关；`false` 退回旧的手动 `tailscale serve` / `publicUrl` |
| `servePath` | `/dsh-mobile` | 自动模式下在已开放 HTTPS 端口下挂载的子路径 |
| `publicUrl` | `''` | 覆盖手机端 Tailscale 访问地址（缺省自动 MagicDNS + 已开放端口 + `servePath`） |
| `publicHttpsPort` | `8443` | 仅 `autoTailscale:false` 且无 `publicUrl` 时拼接的 https 端口 |
| `lanEnabled` | `true` | 局域网直连总开关；`false` 或环境变量 `DSH_MOBILE_LAN=0` 关闭（只保留 Tailscale） |
| `lanBind` | `0.0.0.0` | 局域网模式额外监听的地址（`bind` 为回环时网关改听此地址，同时保留回环管理能力） |
| `lanServiceName` | `dsh-mobile-<主机名>` | Bonjour 广播的实例名（`_dsh-mobile._tcp.local`） |
| `ringBufferFrames` | `2000` | WS 重放环大小 |
| `heartbeatMs` / `deadAfterMs` | `15000` / `45000` | WS 心跳与失联判定 |

## 目录

```
index.js               宿主入口：export const name / inject / apply(ctx, config) + 同源代码设置页路由 /dsh-mobile-gateway
client.js              桌面「设置 → 手机连接」面板（slots: settings.section，React.createElement，无构建）
cordis.patch.yml       bundle patch（含默认 config）
src/
  gateway.js           MobileGateway：路由分发、权限校验、会话视图、模式切换、端点优选（endpoints）、快照
  lan.js               LanChannel：局域网地址枚举、0.0.0.0 监听解析、Bonjour/mDNS（dns-sd -R）广播与状态
  channels.js          通道连通聚合：请求来源分类辅助、手机探测上报清洗/持久化（channel-reports.json）、纯函数 computeChannelStatus（状态/提示码）
  bridge/host.js       真宿主适配层（唯一接触 ctx.* 的地方；全部懒取可选服务）
  bridge/normalize.js  会话/事件归一化与工具命令推导
  routes/{public,admin,sessions,files}.js   REST 路由表
  stream.js + ws.js    零依赖 RFC6455 WebSocket hub：快照 / 事件 / chunk / 审批 / 重放环
  approvals.js         审批 broker：auto 直通、内联确认、幂等、断线委托、审计
  store.js             设备与配对存储（devices.json 0600 原子写、配对码只存哈希、失败锁定）
  files.js             路径围栏文件服务：tree / content / raw(Range, ETag) / diffs
  results.js           工具结果索引、分页、artifacts、会话事件 LRU 缓存
  upstream.js          /ui 反代（cookie 换取、Host/Origin 改写、去 CSP/X-Frame-Options）
  export.js            会话导出 Markdown
  version.js / config.js / http.js / errors.js / util.js / logger.js
src/assets/mobile.html  /m 移动网页兜底页
mock/mock-bridge.js     内存假宿主（脚本化回合：报告/失败/长输出/慢/问候）
mock/server.js          npm run mock 入口
locale/{zh,en}.json
test/                   node:test 契约测试（mock 宿主，零外部服务）
```

## 手机 API 速查（前缀 `/mobile-api/v1`，Bearer 设备令牌）

- 公开：`GET /health`、`POST /pair/complete`；回环限定：`POST /pair/begin`
- 设备：`GET /me`（0.4.1 起含 `channels`：LAN / Tailscale 状态、`current`、`connections`、`selfCheck`、`phoneReport`、`hintCodes`、`hints`）、`PATCH /me`、`GET /devices`、`POST /devices/revoke`、`POST /channel/report`（手机上报本机对 LAN / Tailscale / loopback 的探测结果 `{current, appVersion, platform, probes:[{kind,ok,origin,latencyMs?,error?,hint?,checkedAt}]}`，返回最新 `channels`）
- 桌面管理（仅回环或宿主同源 `/dsh-mobile-gateway/mobile-api/v1/admin/*`；局域网 / Tailscale 客户端 403 `ADMIN_FORBIDDEN`）：`GET /admin/status`（含 `endpoints`、`lanOrigin`、`primaryOrigin`、`lan`、`channel`、`channels`）、`POST /admin/pair/begin`（返回 `endpoints` / `candidates` / `pairUrl`，`me.channels` 同样带通道状态）、`POST /admin/lan/refresh`（重读局域网地址、重发 Bonjour 广播并返回最新 `channels`）、`POST /admin/tailscale/refresh`（重检 Tailscale 并返回最新 `channels`）、`POST /admin/channels/check`（立即执行网关自检并返回 `selfCheck` 与 `channels`）、`GET /admin/devices`（设备项含 `channel` / `channels`）、`PATCH /admin/devices/:id`、`DELETE /admin/devices/:id`、`POST /admin/devices/revoke-all`、`GET /admin/activity`、`GET /admin/qr.svg?text=`
- 概览：`GET /overview`、`/workspaces`、`/workspaces/recent`、`/models`、`/commands?session=`、`/skills?session=`
- 会话：`GET /sessions?q=&archived=1`、`POST /sessions {text?,workspaceId?,model?}`、`GET/PATCH/DELETE /sessions/:id`、`POST /sessions/:id/{input,cancel,model,mode,permission,archive}`、`GET /permission-presets`
- 新会话默认（0.4.11，白名单写入）：`POST /settings/default-permission {preset}`（需 `allowInput` + 桌面 `allowToggleAuto`，仅接受 `defaultOptions`）、`POST /settings/default-model {provider,model,reasoningEffort?}`（需 `allowInput`，按实时模型目录校验路由/推理档）
- 审批：`GET /sessions/:id/approvals`、`POST /sessions/:id/approvals/:aid {decision: allow|deny|allow_session}`（幂等）
- 输入 / 交互：`POST /sessions/:id/input`（0.4.13 起可带 base64 `attachments`，图片直传、文件转 receipt）、`GET /sessions/:id/questions`、`POST /sessions/:id/questions/:qid/answer`、`POST /schedules`、`PATCH /schedules/:id`
- 结果 / 文件：`GET /sessions/:id/results`、`/results/:rid?offset=&limit=&format=raw`、`/artifacts`、`/events?beforeSeq=&limit=`（0.4.12 起可选 `turns=N` 按完整用户轮返回）、`/sessions/:id/questions`、`/export`、`/diffs`、`/diffs/file?path=`、`/changes`、`/changes/:seq/file/:index`、`/jobs`、`/terminals`、`/terminals/:tid/output`（0.4.6 起 `/events`、WebSocket `event` 帧、`/export` 与会话标题/预览都会过滤宿主注入的 `user/message` 上下文，只保留用户本人输入，见下节）
- 文件：`GET /files/tree`、`/files/content`（分页）、`/files/stat`、`/files/raw`（Range / ETag / 304；0.4.3 起补全 mp4/mov/mp3/m4a/wav/flac 等音视频与代码文件的 `Content-Type`，并支持 `?token=<deviceToken>` 供 AVPlayer / 系统播放器带 Range 直接流式播放；0.4.3 起 query token 仅对 `GET /files/raw` 与 WebSocket 握手放行，其余接口只接受 `Authorization` / `x-mobile-token` 请求头，错误日志中的 `token`/`code` 参数会脱敏）
- WebSocket：`/mobile-api/v1/stream?token=<deviceToken>&since=<seq>`；帧 `hello / snapshot / sessions / session / event / chunk / approval / approval_resolved / resync`；客户端可发 `ping / pong / subscribe{sessionId,since?} / unsubscribe / resume{sinceSeq}`

错误体统一 `{ "error": { "code", "message", "details?" } }`；403 常见码：`READ_ONLY`、`PERMISSION_DENIED`、`MODE_TOGGLE_FORBIDDEN`、`PATH_FORBIDDEN`、`ADMIN_FORBIDDEN`、`PERMISSION_PRESET_FORBIDDEN`；400：`PERMISSION_PRESET_UNKNOWN`；409：`MODE_UNSUPPORTED`、`PERMISSION_UNSUPPORTED`、`NO_WORKSPACE`、`SESSION_ACTIVE`、`PAIR_LOCKED`(429)。

## 审批与权限预设（v3 + 0.4.10）

- **权限预设（dsh 唯一定义）**：会话的当前权限来自宿主 `permissionPresets.current(session)`（`Session.permissionPreset`，如 `danger-full-access` / `workspace-write` / `read-only` / `auto` / `custom`）；可选列表来自宿主 `permissionPresets.catalog()`，**不在网关或 App 自造选项**。
  - `GET /permission-presets` → `{options:[{value,name,description?}], defaultOptions:[...], defaultPreset}`，与 dsh 桌面 composer 的权限选择器同一份目录（顺序、value、显示名均由宿主决定；真实 desktop profile 返回 `read-only`/`workspace-write`/`danger-full-access`/`auto` 四档，默认 `danger-full-access`，实验性 `auto` 在 App 中带 EXP 标记并先弹风险确认）。
  - `POST /sessions/:id/permission {preset}` → 调宿主 `permissionPresets.setPreset({sessionId,preset})`，返回 `{ok, currentValue, preset, session}`。未授权 403 `PERMISSION_PRESET_FORBIDDEN`；未知选项 400 `PERMISSION_PRESET_UNKNOWN`；宿主不支持/会话未激活 409 `PERMISSION_UNSUPPORTED`。
  - `Session.hostApprovalPolicy` / `approvalPolicy` 是兼容旧审批卡与工具「自动通过」标记的派生值：按 `permissionPresets.resolve(preset).approval` 将 `never` 映射为 `auto`、`ask` 映射为 `ask`（`danger-full-access` 因此是 `auto`，`read-only`/`workspace-write` 是 `ask`）。**App 的权限标签只读 `permissionPreset`，绝不再由 `approvalPolicy` 反推。**
  - 切权限只改旋钮：**不会**自动通过已挂起的审批（与 dsh `/permission` 一致），并清掉旧的「本次会话允许」豁免，避免更严格预设仍被旧豁免放行。宿主切换时经既有 `permission/preset` 事件 → `_refreshSession` → session 广播同步到手机。
  - 旧 `POST /sessions/:id/mode` 仅为旧版 App 保留；新 App 不再调用。
- 审批卡：宿主会话 `ask` + 手机跟随宿主 → 内联确认卡；`允许一次 / 本次会话允许 / 拒绝` 单击即生效。
- 宿主会话 `auto`（或网关级 `allow_session`）→ 不提醒直接跑；审计 `action: "auto-allow"`（source `host-auto` / `allow-session` / `mode-toggle`）。
- 桌面设备开关 `allowToggleAuto`（默认关，UI 文案「允许切换权限预设」）打开后，手机可调用上面的 `/permission` 切换完整权限目录；未授权 403 `PERMISSION_PRESET_FORBIDDEN`。
- 设备「只读模式」为总开关（发送/审批/切权限全部临时失效，读取不受影响）。

## 用户提问的离线可达与延迟回答（0.4.20）

- **配对设备即可保留问题**：`QuestionBroker.handleHostRequest` 不再要求当前有手机 WebSocket 在线；只要存在 `allowInput && !readOnly` 的已配对设备，就把问题记入 pending。手机下次连接时，`snapshot.pendingQuestions`、`GET /sessions/:id` 与 `GET /sessions/:id/questions` 都能取到；`question` 帧仍实时推给在线手机，回答后广播 `question_resolved`。
- **桌面兜底竞速**：legacy 阻塞式提问同时把请求继续传给桌面 answerer（`next()`）：手机在线时先给 8 秒阅读宽限期，桌面不抢先显示；手机离线/断线时立即交给桌面。桌面先答 → 网关把同一答案回填 pending、广播 resolved；手机先答（包括重连后迟答）→ 直接返回手机答案，桌面请求不再阻塞本轮。`next()` 无桌面 answerer 时忽略错误，继续等手机。
- **定时/超时提问**：`wait.timed` 的提问在前台等待超时（`ASK_TIMED_OUT`）后不再丢弃，保留为 `pending.state='continued'` 并再次广播 `question` 更新；手机之后回答走真实宿主 `userQuestions.answer(agent, callId, batch)`（经 `HostBridge.answerContinuedQuestion`）把答案 steer 进 Agent，成功/失效后清理 pending。手机中途断线且仍在前台等待时会交还桌面（定时提问超时仍会继续运行，不会卡死）。
- **语义对齐桌面**：提交的 `(Recommended)` / `(推荐)` 后缀只用于显示；`POST …/answer` 接受原始或去掉后缀的选项，并统一按 canonical label 回给模型；`(Recommended)` 唯一选项不再被过滤为空。单选同时填 custom 时清空 selected（保持“修改反馈不等于批准”）；多选允许 `selected + custom`；空 selected 且无 custom 是显式跳过；`skipped` 在 iOS 卡片上有独立入口。
- **会话/全局提示**：`publicSession` 新增 `pendingQuestionCount`；会话列表/主页活跃卡/抽屉/Timeline 顶栏/回底浮钮据此显示「等待回答」。`GET /sessions/:id/questions` 仍是手机读取权威来源；回答后会话计数与 pending 同步清理。
- **测试**：`npm test` **97** 项（原 92 + 5 新：推荐后缀规范化、离线配对设备 pending + 重连快照 + 迟答、桌面兜底获胜清 pending、在线宽限期/断线交接、timed continued + RPC）。mock 的提问选项包含 `(Recommended)` 后缀，前端端到端验证去后缀/推荐标签/跳过。

## 会话置顶（0.4.17）

- **宿主持久化置顶**：`HostBridge` 跟随 dsh `workspaceController.follow()` 的 `pinnedSessionIds`（baseline/replace + `pinned` 增量），并新增 `pinSession(sessionId, pinned)` → `workspaceController.pinSession({sessionId})` / `unpinSession({sessionId})`（写入 dsh 的 registry-global pin 集合，按最近置顶在前）。归档时宿主会清掉该会话的置顶；已归档会话置顶由宿主拒绝。
- **API**：`POST /sessions/:id/pin {pinned:true|false}`（auth + `allowInput`）→ `{ok, pinned}`；`GET /sessions` 与 WS `sessions` 帧中每个会话新增 `pinned` 布尔字段；列表排序 **置顶优先**，组内仍是置顶在前（再按 `updatedAt` 倒序）。`GET /sessions?archived=1` 中 archived 会话 `pinned:false`。
- **mock**：会话新增 `pinned:false`，实现 `pinSession`（归档拒绝）、`archiveSession` 清置顶；`GET /admin/mock/pins` 返回 `{pinnedSessionIds, sessions:[{sessionId,title,pinned,archived,updatedAt}]}` 供 UI 测试核对宿主状态。
- **测试**：`test/gateway.test.js` 新增置顶用例（默认 false、置顶后列表首位+宿主持久化、取消置顶幂等、归档清置顶且归档列表仍显示、缺失会话 404）；网关总计 **92** 项。

## 插件管理与定时任务历史结果（0.4.15）

- **插件管理（真实宿主 `ctx.pluginManager`，即 `dsh-plugin-manager`）**：
  - `GET /plugins` → `{available, plugins:[{name,title:{zh,en},description,version,official,optional,installed,enabled,removable,availability,installTarget,readOnlyReason,error,rows[],overrideCount}]}`；由 `pluginManager.listBundles({})` 投影（去掉 base64 图标/原始元数据；`LocalizedText` 转成 zh/en）。
  - `POST /plugins/enabled {name,enabled}` → `pluginManager.setBundleEnabled(name, enabled)`，返回 `result:{application:'applied'|'restart-required'|'overridden'|'failed'|'cancelled', error?, pendingBuilds?, packageResult?}`；成功后广播 WS `plugins_changed`。对已关闭的、随安装提供的官方可选 bundle 直接切换；`availability:'missing'` 的按需官方 bundle 由手机先 `POST /plugins/install {spec:installTarget.spec}`（App 会二次确认下载）。
  - `POST /plugins/inspect {spec}` → `pluginManager.inspect(spec,{})`（只读预检：npm 包名/版本、Git 地址、tarball、绝对路径；返回 accepted 包名/版本/描述 或 refused problem：invalid-spec / already-installed / not-found / not-a-package / not-a-bundle / network / unknown）。
  - `POST /plugins/install {spec}` → `pluginManager.installBundle(spec,{enabled:true})`（宿主 pnpm 安装并启用；可能耗时数十秒；失败时宿主回滚依赖文件；`pendingBuilds` 提示未批准的安装脚本，手机端不代批）。
  - 写路由均需 `allowInput`（只读设备 403/READ_ONLY）；**不暴露** remove/update/版本豁免/任意配置读写。`dsh-mobile-gateway` 自身在 App 列表中被标记为连接依赖且不提供开关。
  - **HMR 事务兼容**：网关 HTTP 监听器在宿主 HMR 加载器中创建，请求回调会继承 HMR 的 `AsyncLocalStorage` 标记；plugin-manager 写操作内部调用 `hmr.runExclusive()` 会报 `HMR transactions cannot be nested`。`HostBridge._outsideHmr()` 在调用 `setBundleEnabled` / `installBundle` 前用 `hmr.executing.exit()` 离开继承的标记（与 HMR 自身 watcher 任务同一机制）；真实桌面宿主上已验证可实时启停并广播 `applied`。
- **定时任务历史结果**：`GET /schedules/results?limit=100` 读取全部任务（`bridge.schedules({limit:200})`），对每个任务调用宿主 `schedule.history({id,limit:50})`，聚合 `lastDelivery` 之外的保存投递记录并按 `deliveredAt` 倒序返回 `{items:[{scheduleId,title,kind,status,prompt,scheduledAt,deliveredAt,targetSessionId,messageId}],total,shown,available,truncated}`。`targetSessionId` 即宿主实际投递 prompt 的会话，App 点按打开该会话查看完整运行结果。真实宿主 `schedule.history` 是公开 Remote API，无需改 DSH。
- **mock**：新增 `/plugins` 4 个接口（示例 bundle、开关、预检、安装）与 `scheduleHistory`（预置 4 条历史 + `runSchedule` 追加记录，且 `lastDelivery.messageId` 与历史一致）；`GET /admin/mock/plugins` 供 UI 测试核对。`npm test` **91**（新增插件列表/开关/预检/安装/拒绝、schedule results 聚合/手动运行/会话关联）。

## 消息通知偏好与定时任务触发通知（0.4.14）

- **定时任务触发通知源**：真实宿主订阅 `ctx.on('schedule/changed', …)`（dsh-schedule 在每次投递写入 `lastDelivery` 后 emit；编辑/暂停也会 emit）。网关启动时读取一次 schedules 作为 `lastDelivery` 基线；之后仅在某个任务的 `lastDelivery`（deliveredAt/messageId/targetSessionId）**确实变化**时，向所有已连接手机广播 WS 帧 `scheduled_task`：
  `{scheduleId, title, kind, sessionId:<targetSessionId>, deliveredAt, messageId}`（`scope:'all'`，`sessionId` 为投递目标会话，供 App 点通知直达）。`GET /schedules`、编辑或暂停不会误触发；mock 的 `runSchedule` 同样更新 `lastDelivery` 并触发回调，供 UI 验证。
- **App 侧消费**：`scheduled_task` → `DSHNotifications.notifyScheduledTask`（受「定时任务通知」开关控制，按 `scheduleId|deliveredAt` 去重，点按进入目标会话）；前台同时显示独立的顶部提醒条（不覆盖「已立即运行」等操作 toast）。
- 通知类型偏好（任务结果 / 任务待确认 / 定时任务，默认全开）保存在 App 本地 UserDefaults；网关只负责产生事件，不感知偏好。测试：`npm test` **89**（新增：`schedule/changed` 基线不误报、首次/第二次投递各发一帧 `scheduled_task`、编辑不触发）。

## 交互闭环：附件、提问与定时任务 CRUD（0.4.13）

- **图片/文件附件**：`POST /sessions/:id/input` 新增可选 `attachments:[{kind:'image'|'file', name, mimeType, data:<base64>}]`；最多 8 个、单个 8 MB、总计 20 MB（body 上限 32 MB）。图片（png/jpeg/webp/gif）直接作为 DSH prompt 的 `{type:'image',mediaType,data,name}` 内容块（由宿主 attachments 服务落盘/校验模型视觉能力）；文件先经宿主 `fileUploads.upload(agent,{data,name})` 换 receipt，再作为 `{type:'file',receiptId}` 进入同一条 prompt。附件名同时以 `📎 图片/文件：name` 追加到可见用户文本，因此手机转录/历史重启后仍能看到发过哪些附件。`session/attachment-invalid` → 400 `ATTACHMENT_INVALID`；宿主无 `fileUploads` → 409 `ATTACHMENT_UNSUPPORTED`。
- **`ask_user_question` / Plan Review 交互**：新增 `QuestionBroker`。真实宿主上以 `ctx.on('user-questions/request', handler, {prepend:true})` 作为 waterfall answerer。0.4.20 起手机配对且 `allowInput` 时，即使 WS 暂时不在线（App 切后台/断线）也会保留 pending，由桌面端作为兜底；详见 0.4.20 节。`GET /sessions/:id/questions` / session detail 的 `pendingQuestions` 与 WS `question` 帧给 App 完整问题（`qid/sessionId/callId/questions[{id,question,header?,detail?,options[],multiSelect?,intent?}]/state/createdAt`）；`POST /sessions/:id/questions/:qid/answer {answers:[{id,selected:[labels],custom?}]}` 返回答案并让原 turn 继续；响应后广播 `question_resolved`。Plan review 是同一个请求：`questions[0].intent.kind='plan-review'`、`detail` 为计划 Markdown、选项为宿主给的 `Approve / Keep planning`。单选 `custom` 按 DSH 语义覆盖 `selected`（因此"选 Approve 又写备注"会成为修改反馈，不会被当成批准）；空回答视为跳过。mock：prompt 含「先问我 / 提问测试 / ask_ui_question」时进入同一提问-等待-续跑流程。
- **定时任务新建/编辑**：`POST /schedules {title,prompt,timing,target}`、`PATCH /schedules/:id {title?,prompt?,timing?,target?,active?,expectedUpdatedAt?}`，走宿主 `schedule.create(req, undefined, signal)` / `schedule.edit({id,action:'update',patch,expectedUpdatedAt})`（真实宿主已验证公开 API；`target` 支持 `new_once`（默认新会话首次创建后复用）/`new`/`session`，无 model 字段）。`ScheduleInputError` 的 bare code（`invalid_rule/invalid_prompt/not_future/invalid_time_zone/...`）统一映射为 400 `SCHEDULE_INPUT_INVALID`（details.reason），`schedule_conflict` 仍为 409 `SCHEDULE_CONFLICT`。iOS 表单支持 daily / weekly / every / cron / at / after 六种规则与工作区/指定会话目标；`at` 以 `{date,time,time_zone}` 传给宿主。
- **测试**：`npm test` **88** 项（新增附件校验/用户消息/ mock 完成、提问 WS+REST+回答续跑+无重复/详情 pending、计划/多项答案语义、定时任务创建/编辑/乐观锁/删除/错误映射、HostBridge prompt 内容块 + schedule 请求形状）。mock 新增 `POST /admin/mock/seed-turns`（见 0.4.12）与 `GET /admin/mock/schedules`。

## 历史分页与「加载更早」（0.4.12）

- **根因**：`GET /sessions/:id/events` 原来按原始事件数切 200 条一页；真实会话里一轮会有几百条 `tool/call` / `tool/result` / 阶段 `assistant/message`，于是最新一页常只包含某一轮的尾巴（无 `user/message`、无 `turn/start`），再点「加载更早的消息」拿到的仍是同一轮里的过程事件，界面上几乎不变；同时网关 `HostBridge.history` 误把 `maxMessages` 放进 `address`，宿主按默认 50 条消息截断，更早的轮次永远取不到。
- **宿主契约修正**：`HostBridge.history` 按 DSH `SessionPageRequest` 把 `maxMessages`、`beforeSeq`、`turnWindow` 放在请求顶层，并返回宿主的 `cursor`、`hasMore`、`nextBeforeSeq`。使用 DSH 原生 `turnWindow: {minMessages:1, minTurns:N}` 请求整轮；普通 `/results`/导出等历史读取仍限制为最近 120 条消息（`turnWindow` 请求最多 5000 条消息，避免消息数上限先于轮次边界触发）。
- **按整轮分页**：`GET /sessions/:id/events?turns=8`（`turns` 1..20，缺省仍兼容旧 `limit` 原始分页）返回最近 N 个完整 turn：每页从 `turn/start` 开始，包含其后的 `user/message`、过程事件、阶段/最终回答与 `turn/end`。旧页用 `beforeSeq=<上一页首条 seq>` 往回取。宿主无 `turnWindow` 时回退为对缓存可见事件按 `user/message` 边界分组。
- **大轮次页预算**：单轮事件过多时按 1500 条原始事件的软预算，从末尾整轮向前取，只裁到 `turn/start` 边界（绝不拆开最新轮）；例如 6 轮共 1 万条事件会分成若干页，每页至少一整轮且都有用户问题和最终答复。`hasMore` 只在还有更早用户轮次时为真，游标 `nextBeforeSeq` 为当前页首条 seq。
- **mock**：`history()` 支持 `turnWindow` / `beforeSeq`（与宿主相同的消息计数与 `turn/start` 边界）；新增 `POST /admin/mock/seed-turns`（`seedTurnsHistory`）用于构造多轮+工具噪声历史。测试 **83** 项：宿主桥请求形状/游标、按轮分页（10 轮×130 对噪声 → 初始 8 轮含问题、再加载余下 2 轮、无重复/无注入上下文）、预算裁剪边界、`turns` 校验等。

## 每轮改动成果（0.4.10）

- **修复 App 权限显示与 dsh 不一致**：先前 App 只看 `approvalPolicy` 的 `ask`/`auto`，且网关把非 `auto` 的预设一律映射为 `ask`，所以 dsh 显示「完全权限」的会话在 App 里却是「逐次确认」，选项也只有自造的两种。
- 网关新增 `permissionCatalog()` / `setPermissionPreset()`（宿主桥）及 `GET /permission-presets`、`POST /sessions/:id/permission`；`allowToggleAuto` 门控改为看完整权限目录是否存在，不再依赖 `auto` 选项是否存在。`_liveInfo()` 根据 `permissionPresets.resolve(preset).approval` 计算旧审批字段。
- iOS 新增 `PermissionPresets.swift`：按 `dsh client-ui-permission-presets` 的规则把内置 value 映射为产品文案（仅可查看 / 工作区内修改 / 完全权限 / 自动审查 + EXP），自定义字段按 kebab-case → Title Case；`ModeCapsule` 变为宿主目录菜单，选中即走 `setPreset`；`danger-full-access` / `auto` 先弹与 dsh 一致的风险确认（复选框 + 取消 / 启用）；`auto` 为实验标记。App 端会话行、会话面板、设置页、时间线状态均改为权限预设文案。
- mock：`permissionCatalog()` 与真实 desktop 当前宿主一致（`read-only` / `workspace-write` / `danger-full-access` + 实验性 `auto`，`defaultOptions` 为前三档；mock 默认 `workspace-write` 便于驱动审批流）；`setPermissionPreset` / `POST /admin/mock/session-preset` 可模拟桌面端切换并广播；`fail-next-mode` 同时用于权限切换失败注入。旧 `/sessions/:id/mode` 保留兼容。
- iOS 端测试：`PermissionPresetTests`（3 项）覆盖标签、自定义名、目录解码；UI `test16` 验证菜单恰为宿主三档、完全权限风险确认、以及 mock 模拟桌面端切换后 App 实时同步；`test03`/`test10`/`test11` 改走真实权限预设路径（切预设不自动批准挂起审批）。

## 会话默认与紧凑过程（0.4.11）

- **新会话默认权限**：`POST /settings/default-permission` 调用宿主 `settingsController.mutate('permission', [{op:'set',path:['defaultPreset'],value:preset}], revision)`，与 dsh General 设置页写的是同一字段；只影响之后新建的会话，现有会话权限不变。`auto` 与未知值 400 `SETTINGS_INVALID`；桌面未允许 `allowToggleAuto` 时 403 `PERMISSION_PRESET_FORBIDDEN`；宿主冲突/只读/拒绝映射为 409 `SETTINGS_CONFLICT` / `SETTINGS_READONLY` / `SETTINGS_REJECTED`。
- **新会话默认模型**：`POST /settings/default-model` 按宿主 `modelController.catalog()` 校验 provider/model/可选 reasoning effort，再调用 `agentDefaultModel.saveSelection({provider,model,reasoningEffort?})`；只影响未显式指定模型的新会话。未知路由 400 `MODEL_UNKNOWN`、未知推理档 `MODEL_EFFORT_UNKNOWN`。
- **写入边界**：只有以上两个白名单端点能改宿主配置；不暴露通用 settings 读写，也不能通过它们接触 provider API Key、凭据命名空间、终端/子智能体等桌面高级配置。默认权限仍受现有 `allowToggleAuto` 授予约束；两个端点都需 `allowInput`。iOS `AppState+Settings.swift` 负责确认、错误 toast、更新本地 catalog/overview 与清掉 `lastModelKey`，主页/新会话立即跟随新默认；`AppState.send` 按本地「繁忙时的发送行为」发送 `steer` 或 `queue`。
- **时间线纯逻辑**：`ProcessRun`（起止/阶段/最多保留步骤）/ `ModelRetryStep`（`llm/retry` + `llm/retry-started`）由 `TimelineBuilder` 归并为一轮一个紧凑摘要；阶段回复收纳为过程 note，正常完成轮不再发「第 N 轮完成」分隔线（停止/错误/达到 max tokens 仍保留提示）；实时工具执行期间丢弃重复的阶段流式缓冲，避免在主会话闪现中间文本。
- **测试**：网关 `npm test` 增补默认权限/模型白名单写入、校验、权限门控、未来会话生效与失败注入；iOS 单测 29 条（新增重试/计时/关键步骤上限/实时流边界/主题跟随系统等）；UI `test17` 验证会话与交互设置、风险确认、主页跟随默认模型、新会话继承默认权限与模型、实时紧凑过程条、排队发送及恢复默认值。

## 每轮改动成果（0.4.9）

- **`GET /sessions/:id/changes`**：dsh 的 `workspace/changes` 事件只带 `{turn}`，摘要存在宿主的 `ctx.workspaceChanges` 里。网关按事件的 `seq` 调 `workspaceChanges.summary(sessionId, seq)`，返回 `{changes:[{seq,turn,cwd,files:[{path,display,added,deleted,binary?,oversized?}],total,added,deleted,snapshot?}]}`。同一 turn 只保留最后一次宣告（与 dsh deliverables 一致）；宿主没有 `workspaceChanges` 服务时返回 `{changes: []}`（兼容旧宿主）。
- **`GET /sessions/:id/changes/:seq/file/:index`**：按摘要 `seq` 和文件下标取该轮逐文件 diff，直接转发宿主 `workspaceChanges.diff()` 的 `text`（带 hunks，每行保留 `+`/`-`/空格前缀）/`binary`/`oversized` 形状。该接口需要 `allowFiles`。
- iOS 0.4.9 对应：轮末「本轮改动」卡片列出本轮改动的文件与新增/删除行数，点文件看本轮 diff；「关键步骤」按 dsh process-group 语义在阶段回复处切分，标题用与 `process-activity.ts` 相同的工具活动分类，默认折叠、点标题才展开；顶栏会话面板展示运行环境与后台任务/终端（复用既有会话详情、`/jobs` 和 `/terminals`，无需新增网关接口）。
- mock 宿主写文件后也会追加 `workspace/changes` 并保存 summary/diff，`POST /admin/mock/session-job` 只用于给 UI 测试 seed 后台任务。

## 工作区归属同步（0.4.8）

- **修复真实宿主上工作区 ID/归属丢失**：网关在桌面端启动早期挂载时，`workspaceController` 可能还没就绪，`HostBridge` 用了 `workspaceRegistry.list()` 的回退值（实体字段是 `id` 不是 `workspaceId`）且不再重试。结果 `/workspaces` 缺 `workspaceId`、会话没有 `workspaceId`，App 只能把会话按 cwd 分组。现在统一规范化两种形状（`workspaceId ?? id`，保留 `sessionIds`），并在 `internal/service` 事件、请求入口与 1s 重试里补挂 `workspaceController.follow`（baseline → upsert / remove / order / archived 全量跟随）。
- **`sessionIds` 账本下发**：`GET /workspaces`（含 `/workspaces/recent`）、WS `snapshot` 的每个工作区新增 `sessionIds` —— 与 dsh 桌面「工作区」浏览器使用的同一份权威归属账本。**归属只认账本，不按 cwd 猜**：不在任何 `sessionIds` 里的独立会话（即使 cwd 恰好等于某工作区路径）属于唯一的「未分组」，而不是各自成组。
- **新增 WS 帧 `{"type":"workspaces","data":{"workspaces":[…]}}`**：dsh 端新建/删除/重命名工作区、把会话移入/移出工作区、调整工作区顺序时，网关实时推给已连接设备（同时在 `onWorkspacesChanged` 时刷新 sessions 的 `workspaceId`）。手机左栏无需重新打开/下拉即可与 dsh 完全一致。
- iOS 端 `WorkspaceGrouping` 按同一规则派生分组：工作区保持 host 顺序，组内会话按更新时间倒序（dsh 默认 `updated` 排序），未选中 blank「新会话」与归档会话按 dsh 的可见性规则隐藏，全部未归类会话汇入末尾唯一的「未分组」。

## 宿主接口兼容修复（0.4.7）

- 发送指令：网关 `HostBridge.input` 调用宿主 `sessionController.prompt(request, signal)` 时补传 `AbortSignal`（30s 准入超时）。宿主入口会立即执行 `signal.throwIfAborted()`，此前漏传导致「会话任务完成后发后续指令」报 `Cannot read properties of undefined (reading 'throwIfAborted')`。注意：`mode:'steer'` 用于运行中插话，`'queue'` 用于空闲续聊。
- `HostBridge._agentFor`：真实宿主 `sessionController.resolveAgent(sessionId)` 直接返回 Agent 对象（不是 `{agent}` 包装），修复后 `/commands`、模式切换、终端输出在真实宿主上恢复可用。
- 定时任务：`run` / `edit` 调用按宿主契约补传 `AbortSignal`（`edit(request, actorSessionId, signal)`）。

## 会话事件过滤（0.4.6）

真实宿主会把「模型可见的上下文」也写成 `user/message` 事件，用 `data.source.kind` 区分来源（见宿主 `MessageSourceMap`）：`time-context`、`runtime-context`、`skill-catalog`、`ptc-mode`、`model-selection`、`tool-jobs`、`subagent-settled`、`compact-checkpoint`、`goal`/`tool-goal`、`agent-instructions`、`cua-activity`、`retry`、`user-approval` 等，正文多为 `<system-reminder>…</system-reminder>` 或 `[model changed: …]` 之类的模型上下文。

- 只有用户本人发出的 `user/message`（`source.kind` 为 `user` / `user-rpc` / `user-question-reply`，或旧数据缺少 `source`）才会下发给手机；其余来源在事件缓存、`/events` 分页、WebSocket 实时 `event` 帧、`/export`、`deriveTitle` / `eventPreviewText` 各处统一剔除（原始 `seq` 不变，不影响结果 `r_<seq>` 关联）。
- 用户消息正文里若内嵌 `<system-reminder>…</system-reminder>` 块，会先剥离再下发；只含提醒块的消息整条视为系统上下文。
- iOS 端 `TimelineBuilder.visibleUserMessageText` 与事件入库再做一层同样规则的兜底过滤，旧版网关下也不会把提醒渲染成用户气泡。

## 本地联调与测试

```sh
npm install
npm test                          # 97 项测试：网关契约 / 单元 / 局域网 LanChannel / 通道状态与提示 / 宿主桥加载（全部 mock，零外部服务）
npm run mock                      # 127.0.0.1:30800 假宿主；终端打印 6 位配对码与 pair link；输入 p 重新出码
PORT=31800 npm run mock           # 换端口
DSH_MOBILE_LAN=0 npm run mock     # 关闭局域网广播（仅回环，给 UI 测试/离线联调）
```

iOS 模拟器联调：Mock 模式下 App 连接 `http://127.0.0.1:30800`（模拟器共享 Mac 回环），配对码用 `npm run mock` 打印的值。对真实宿主联调时，同一 Wi‑Fi 的 iPhone 可直接在配对页「附近 Mac」里自动发现这台 Mac；模拟器也可用桌面面板里的局域网地址 `http://<局域网 IP>:30800` 走 LAN 直连验证。

## 安全边界

- 回环管理接口（`/admin/*`、`/pair/begin`）仅接受「直连回环 + 无转发头 + Origin 为空或回环」，或经宿主同源桌面面板（`/dsh-mobile-gateway`）访问；来自局域网 IP、经 `tailscale serve` 转发或带转发头的请求一律 403（`ADMIN_FORBIDDEN` / `LOOPBACK_ONLY`）。
- 局域网通道按设计为明文 HTTP + Bonjour 广播，仅提供与 Tailscale 通道相同的设备令牌鉴权（REST Bearer / WS token）；不要在不可信公共 Wi‑Fi 上配对或传输敏感内容，必要时设 `lanEnabled:false` 只用 Tailscale。
- 配对码 6 位、5 分钟 TTL、一次性、只存 `sha256(salt:code)`；连续错误 8 次锁 10 分钟。
- 设备令牌 32 字节随机，磁盘只存哈希；吊销后 REST 立刻 401、WS 以 4001 踢下线。
- 文件访问有路径围栏：仅会话工作区根 + `~/.dsh/artifacts`、`~/.dsh/attachments`；拒绝 `~/.ssh`、`~/.dsh/profiles`、`~/.config` 等与 `../` / 符号链接逃逸。
- 日志（`~/.dsh/mobile/gateway.log`）与活动日志只记设备、动作、工具名、命令摘要，不记消息正文与令牌。
- 宿主设置写入口仅限 `permission.defaultPreset` 与 `agent-default-model` 两个白名单操作（0.4.11），不提供任意 settings 命名空间透传；`default-permission` 另受 `allowToggleAuto` 与 `allowInput` 双重门控，`default-model` 需 `allowInput`，均要求设备非只读。
