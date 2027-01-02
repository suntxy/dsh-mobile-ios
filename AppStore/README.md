# App Store 上架材料 · dsh mobile terminal

- App Store 名称：**dsh mobile terminal**（`dsh mobile` 在 App Store 已被占用，故采用此名称；App 图标与品牌仍是 dsh mobile）
- Bundle ID：`com.adriansunny.dshmobile`；App Store Connect App ID：`6849469830`
- 版本：线上 **0.4.23 (31)**；最新提交 **0.4.27 (43)**
  - 2026-12-31：0.4.27 (36) 被 Guideline 4.1(a) Copycats 拒绝（审核称 App 图标与副标题引用 DeepSeek）→ 先以 0.4.27 (39) 做了一版过度的图标/界面/文案重做，未通过前主动撤回。
  - 2027-01-01：按产品真实定位重做，**App 图标与界面恢复上一版原样**（原 M 鲸跃图标、原界面）；只改 App Store 文案，定位为「**DSH 手机遥控器**」，移除全部 DeepSeek 关键词，仅保留 DSH；以 **0.4.27 (41)** 重新提交，状态「等待审核」。
  - 2027-01-03：按用户反馈修复「首次使用引导」与「历史配对记录/无需重复配对」：撤下 41，以 **0.4.27 (43)** 重新提交（提交 ID `fd43a510-9f68-426f-8c85-a556044afb70`，02:40 CST），状态「等待审核」。
  - 源码 `project.yml` 的 `CURRENT_PROJECT_VERSION` 已恢复为 29；Xcode Cloud 构建使用自己的构建号，0.4.27 分发构建为 **43**（commit `2690ad4`，前一个构建 41 的提交为 `ce4a697`）。
- 定价：中国区基准 **¥8.00 买断**；全球 **175** 个店面可用；无 IAP / 订阅 / 广告
- 类别：开发者工具（主要）/ 效率（次要）；年龄分级 **4+**
- 本地化：简体中文（主要）、English (U.S.)、English (Australia)（同一份英文元数据）
- **当前状态：已上架 App Store — 0.4.23 (31)**
  - App Store：<https://apps.apple.com/us/app/dsh-mobile-terminal/id6849469830>（美区等商店可查；中国大陆区 lookup 暂未返回）
  - 原提交记录：2026-12-28 10:32（Asia/Shanghai）提交，提交 ID `1f33fa32-2d1d-4dba-a971-808155276681`；已选择「自动发布此版本」
- **0.4.27 审核记录**
  - 2026-12-31：0.4.27 (36) 被 Guideline 4.1(a) Copycats 拒绝（原文：*the app's icons and subtitle includes references to DeepSeek*）→ 重新提交 0.4.27 (39)（提交 ID `e0de444c-c143-4fea-ba4a-930bd35af883`，17:27 CST，等待审核）。
  - 2027-01-01：按用户反馈撤回 0.4.27 (39) 的提交（旧提交状态「已移除」，版本显示「被开发者拒绝」），恢复上一版图标 / 界面，只修订文案并重拍截图；**10:25 CST 以 0.4.27 (41) 重新提交**，新提交 ID `ff854727-2279-4cc0-8240-4e209a4f7bcf`，状态「等待审核」。
  - 最终 0.4.27 (41) 的文案：副标题中文「**DSH 手机遥控器**」/ 英文「**DSH phone remote for Mac**」；推广文本、关键词、描述、新增内容全部只保留 DSH 称呼，不出现 DeepSeek；描述开头即说明「dsh mobile 是 DSH 的手机遥控器」。

## 文件

| 文件 | 用途 |
|---|---|
| `metadata-zh-Hans.md` / `metadata-en-US.md` | 名称、副标题、推广文本、关键词、描述、此版本新增内容（已校验字符上限；DSH 文案修订版） |
| `review-notes.md` | App 审核信息备注（英文，说明 4.1(a) 文案修订、恢复上一版图标/界面、DSH 主机依赖、配对步骤、权限说明与演示视频链接） |
| `app-privacy-plan.md` | App 隐私问卷 →「不收集数据」及依据 |
| `age-rating-plan.md` | 年龄分级问卷逐项答案（结果 4+） |
| `pricing-availability-plan.md` | ¥8 买断 + 全球市场设置 |
| `../../docs/app-review/demo.mp4` | App Review 演示视频（43.3s，iPhone 模拟器 + 本地演示主机，静音录制；说明见 `docs/app-review/README.md`） |
| `screenshots/iphone-6.3/` | 5 张 iPhone 6.1/6.3" 截图（1206×2622），上传到 ASC「带灵动岛的 iPhone（中等显示屏）」（0.4.27 最终版，恢复上一版界面的中性演示数据） |
| `screenshots/ipad-13/` | 5 张 iPad 13" 截图（2064×2752），上传到 ASC「iPad 13 英寸显示屏」（0.4.27 最终版，恢复上一版界面的中性演示数据） |
| `screenshots/iphone-6.9/` | 原始 6.9" 截图（1320×2868），作为 `iphone-6.3/` 的 1206×2622 尺寸来源，未直接上传 |

## 公开 URL（已推送到公开仓库 main）

- 隐私政策：<https://github.com/suntxy/dsh-mobile-ios/blob/main/PRIVACY.md>
- 支持页面：<https://github.com/suntxy/dsh-mobile-ios/blob/main/SUPPORT.md>
- 营销页：<https://github.com/suntxy/dsh-mobile-ios>
- 问题反馈：<https://github.com/suntxy/dsh-mobile-ios/issues>

## App Store Connect 已填写内容（2027-01-01 最终版）

- [x] App 信息：名称 `dsh mobile terminal`；副标题中文「**DSH 手机遥控器**」/ 英文「**DSH phone remote for Mac**」（中文 / 英语美国 / 英语澳大利亚均保存）；主要语言简体中文；类别开发者工具 + 效率；内容版权「否」；年龄分级 4+
- [x] 版本页文案：3 个本地化的推广文本、描述、关键词、此版本的新增内容均替换为 DSH 文案；审核备注更新为 build 41
- [x] App 隐私：已发布「未收集数据」；隐私政策 URL 已填写（简体中文 / 英语美国 / 英语澳大利亚）
- [x] 价格与销售范围：中国大陆基准价 **CNY 8.00**，175 个国家或地区可用；自动换算其他地区价格
- [x] 审核信息：取消「需要登录」；联系人已填（姓名 Yuan Sun / 邮箱 adriansunny0615@gmail.com / 用户提供的联系电话）；备注含 DSH 主机依赖、测试步骤、权限说明与 demo 视频
- [x] App 合规（中国大陆）：安全评估 →「否」；人工智能生成或合成内容 →「否」；两项 ASC 状态均为「有效」
- [x] 构建版本：**0.4.27 (43)** 已附加到 iOS 0.4.27 版本；旧 build 41 已从该版本移除
- [x] 截图：iPhone 5 张 + iPad 5 张（恢复上一版 UI 重新采集），已替换掉 0.4.27 (39) 的旧截图
- [x] 版本发布：自动发布此版本
- [x] 已点击「提交以供审核」→ 新提交 `fd43a510-9f68-426f-8c85-a556044afb70` 状态「等待审核」（2027-01-03 02:40 CST）
- [x] 2027-01-03 再次把 3 个本地化的「此版本的新增内容」与「描述」更新为补充首次安装网关步骤与已保存电脑功能；build 43 审核备注 3987 字符（余 13）

## 说明

- App Store 页面顶部图标 / App 记录图标仍是线上 0.4.23 (31) 的版本图标；**0.4.27 (41) 的编译产物已确认打包回上一版原图标「M 鲸跃 · 海盐蓝」**（`tools/app-icon/` 源稿与 `AppIcon.appiconset` 均恢复）。
- 2026-12-31 的 0.4.27 (39) 曾提交「Terminal Prompt」新图标与中性文案，但用户反馈去掉 DSH 定位后普通人看不懂 App 功能、原图标更好看；因此该提交已撤回，**该方案被本文件最终版取代**。
- 2027-01-01 重拍的截图仍使用中性 mock（Northstar Chat、Adrian’s MacBook Pro、产品工作区），不出现 DeepSeek Chat；因 App 界面已恢复上一版，截图也重新采集为旧界面。
- App 预览（视频）没有上传到 ASC；演示视频链接已写在审核备注中，`docs/app-review/demo.mp4` 也已在公开仓库。
- iPhone Duo 截图未上传；本次提交未被 ASC 要求。
- ASC 版本在审核通过前不会公开；「已提交」不等于「已通过审核」或「已上线」。
- 2027-01-03 0.4.27 (43)：首次打开引导改为「3 步」并明确顺序：**先在 Mac 的 DSH 安装 dsh-mobile-gateway 网关插件（默认没有）→ 再在 DSH 设置 → 手机连接 生成配对码 → 手机连接**；配对记录（含 token）存入 Keychain 历史，离线页提供「更换或新增电脑（保留已保存记录）」入口，配对页显示「已保存的电脑」可一键重新连接；临时网络故障恢复后无需重新配对。
- 风险提醒：Apple 原始驳回原文把 App 图标也列为引用 DeepSeek 的内容；按用户要求恢复原图标后，审核仍可能再次就图标提出问题。
