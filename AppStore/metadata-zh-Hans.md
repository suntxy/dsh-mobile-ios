# App Store 元数据 · 简体中文（zh-Hans）

> 适用范围：`dsh mobile terminal` / Bundle ID `com.adriansunny.dshmobile`；首次提交版本 **0.4.23**（构建 **31**）。

| 字段 | 内容 | 长度 |
|---|---|---|
| App 名称 | dsh mobile terminal | 19/30 |
| 副标题 | 远程查看并操控 Mac 上的 DSH 会话 | 21/30 |
| 推广文本 | 一次购买，无订阅、无广告。把 Mac 上的 DeepSeek Harness 带到 iPhone 与 iPad：实时查看会话、处理审批、管理定时任务与工作区文件。需在 Mac 上运行 DSH 桌面端与开源网关。 | 105/170 |
| 关键词 | DeepSeek,Harness,DSH,AI,Agent,远程,控制,会话,工作区,文件,终端,定时任务,通知,编程,助手 | 62/100 |
| 技术支持 URL | https://github.com/suntxy/dsh-mobile-ios/blob/main/SUPPORT.md | — |
| 隐私政策 URL | https://github.com/suntxy/dsh-mobile-ios/blob/main/PRIVACY.md | — |
| 营销 URL（可选） | https://github.com/suntxy/dsh-mobile-ios | — |
| 版权 | 2026 Yuan Sun | — |
| 主要类别 | 开发者工具（Developer Tools） | — |
| 次要类别 | 效率（Productivity） | — |
| 年龄分级 | 4+（ASC 年龄分级问卷结果；见 age-rating-plan.md） | — |
| 定价 | 买断付费：中国区基准价 **¥8.00**；全球所有国家/地区上架（其他地区由 Apple 自动等值换算） | — |
| App 内购买 | 无（无订阅、无内购、无广告） | — |

## 描述

```text
dsh mobile 是 DeepSeek Harness（dsh）的社区非官方 iOS 客户端，让你在 iPhone 和 iPad 上远程查看并操控 Mac 上的 DSH 会话与工作区。

无论你是在沙发上、通勤路上还是外出，都可以随时掌握 Mac 上 Agent 的工作进度，处理审批与提问，查看生成的报告、图表和代码。

【实时会话与完整 Markdown】
• 与 DSH 桌面端同步：WebSocket 实时流式更新，断线自动重连
• 完整回答排版：标题、列表、引用、代码高亮、表格、任务清单
• 回答里的本地文件链接、图片与 inline code 文件提及可直接点开 App 内查看
• 整轮历史分页，长会话也能快速回看

【过程、审批与提问】
• 紧凑过程条：关键步骤、工具调用与用时一目了然，需要时展开完整过程
• 工具审批与 Plan 审查：允许一次 / 本次会话允许 / 拒绝，或填写反馈修改
• ask_user_question 交互式提问：单选、多选、补充说明、跳过
• 按会话切换权限预设与模型

【定时任务与通知】
• 查看、新建、编辑、暂停、恢复和删除定时任务
• 支持 daily / weekly / every / cron / at / after 等规则
• 任务完成、审批、提问与定时提醒的本地通知；锁屏通知可快捷批准或拒绝
• 任务历史结果列表，点按直接回到对应会话

【工作区文件与产物】
• 工作区文件树、结果文件与每轮改动 diff
• 代码语法高亮、Markdown、CSV、图片、PDF、HTML 与音视频预览
• 生成的图表、报告、表格等产物可直接查看、复制或分享
• 回答中的本地文件链接与内嵌图片可直接点开查看

【连接与隐私】
• 同一 Wi‑Fi 局域网自动发现（Bonjour），或经 Tailscale 加密隧道远程连接
• 扫码配对，设备令牌保存在系统钥匙串
• 不经过开发者运营的服务器，会话与文件只在你自己的 Mac 与 iPhone/iPad 之间传输
• 支持中文 / English，浅色 / 深色主题，iPhone 与 iPad 自适应布局

【使用前请准备】
• 在 Mac 上安装并运行 DeepSeek Harness 桌面端
• 在 DSH 中安装开源配套网关 dsh-mobile-gateway（详见支持页面）
• iOS 17.0 或更高版本

dsh mobile 是社区开源项目，与 DeepSeek 官方无关。DeepSeek、DeepSeek Harness 等名称与商标归其权利人所有。
```

## 此版本的新增内容

```text
dsh mobile 首个公开版本（0.4.23）。

• 实时会话与完整 Markdown；回答里的本地文件链接、内嵌图片与 inline code 文件提及可直接点开 App 内查看
• 工具审批、Plan 审查、交互式提问、权限预设与模型切换
• 定时任务、历史结果与本地通知；锁屏快捷审批
• 工作区文件、结果与逐文件 diff；代码高亮、图片、PDF 与音视频预览
• 插件管理、后台 Jobs 与终端；相册 / 文件附件与语音输入
• iPhone 与 iPad 自适应布局，浅色 / 深色主题，中文 / English
```
