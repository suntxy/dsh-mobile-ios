# App Store 上架材料 · dsh mobile terminal

- App Store 名称：**dsh mobile terminal**（`dsh mobile` 在 App Store 已被占用，故采用此名称；App 图标与品牌仍是 dsh mobile）
- Bundle ID：`com.adriansunny.dshmobile`；App Store Connect App ID：`6849469830`
- 版本：线上 **0.4.23 (31)**；最新提交 **0.4.27 (39)**（0.4.27 (36) 于 2026-12-31 被 Guideline 4.1(a) Copycats 拒绝后修订重提）
  - 源码 `project.yml` 的 `CURRENT_PROJECT_VERSION` 为 30；Xcode Cloud 构建会使用自己的构建号，0.4.27 分发构建为 39。
- 定价：中国区基准 **¥8.00 买断**；全球 **175** 个店面可用；无 IAP / 订阅 / 广告
- 类别：开发者工具（主要）/ 效率（次要）；年龄分级 **4+**
- 本地化：简体中文（主要）、English (U.S.)、English (Australia)（同一份英文元数据）
- **当前状态：已上架 App Store — 0.4.23 (31)**
  - App Store：<https://apps.apple.com/us/app/dsh-mobile-terminal/id6849469830>（美区等商店可查；中国大陆区 lookup 暂未返回）
  - 原提交记录：2026-12-28 10:32（Asia/Shanghai）提交，提交 ID `1f33fa32-2d1d-4dba-a971-808155276681`；已选择「自动发布此版本」
- **0.4.27 审核记录**：0.4.27 (36) 被 Guideline 4.1(a) Copycats 拒绝（审核称图标与副标题引用 DeepSeek）→ 已更换原创图标、中立副标题与全部品牌文案，重新提交 0.4.27 (39)
  - 2026-12-31 17:27（Asia/Shanghai）重新提交成功：提交 ID `e0de444c-c143-4fea-ba4a-930bd35af883`，状态「正在等待审核」；已附 build 39、替换全部截图，并更新 3 个本地化的副标题 / 描述 / 关键词 / 推广文本 / 新增内容与审核备注

## 文件

| 文件 | 用途 |
|---|---|
| `metadata-zh-Hans.md` / `metadata-en-US.md` | 名称、副标题、推广文本、关键词、描述、此版本新增内容（已校验字符上限） |
| `review-notes.md` | App 审核信息备注（英文，含 Mac 主机依赖、配对步骤、权限说明与演示视频链接） |
| `app-privacy-plan.md` | App 隐私问卷 →「不收集数据」及依据 |
| `age-rating-plan.md` | 年龄分级问卷逐项答案（结果 4+） |
| `pricing-availability-plan.md` | ¥8 买断 + 全球市场设置 |
| `../../docs/app-review/demo.mp4` | App Review 演示视频（43.3s，iPhone 模拟器 + 本地演示主机，静音录制；说明见 `docs/app-review/README.md`） |
| `screenshots/iphone-6.3/` | 5 张 iPhone 6.1/6.3" 截图（1206×2622），上传到 ASC「带灵动岛的 iPhone（中等显示屏）」（0.4.27 重提版，中性演示数据） |
| `screenshots/ipad-13/` | 5 张 iPad 13" 截图（2064×2752），上传到 ASC「iPad 13 英寸显示屏」（0.4.27 重提版，中性演示数据） |
| `screenshots/iphone-6.9/` | 原始 6.9" 截图（1320×2868），作为 `iphone-6.3/` 的 1206×2622 尺寸来源，未直接上传 |

## 公开 URL（已推送到公开仓库 main）

- 隐私政策：<https://github.com/suntxy/dsh-mobile-ios/blob/main/PRIVACY.md>
- 支持页面：<https://github.com/suntxy/dsh-mobile-ios/blob/main/SUPPORT.md>
- 营销页：<https://github.com/suntxy/dsh-mobile-ios>
- 问题反馈：<https://github.com/suntxy/dsh-mobile-ios/issues>

## App Store Connect 已填写内容（2026-12-28 提交）

- [x] App 信息：名称 `dsh mobile terminal`；副标题中文「Mac 远程终端与工作区」/ 英文「Remote terminal & workspace」；主要语言简体中文；类别开发者工具 + 效率；内容版权「否」；年龄分级 4+
- [x] App 隐私：已发布「未收集数据」；隐私政策 URL 已填写（简体中文 / 英语美国 / 英语澳大利亚）
- [x] 价格与销售范围：中国大陆基准价 **CNY 8.00**，175 个国家或地区可用；自动换算其他地区价格
- [x] 审核信息：取消「需要登录」；联系人已填（姓名 Yuan Sun / 邮箱 adriansunny0615@gmail.com / 用户提供的联系电话）；备注含 host 依赖、测试步骤、权限说明与 demo 视频；附 43 秒演示视频链接
- [x] App 合规（中国大陆）：安全评估 →「否」；人工智能生成或合成内容 →「否」；两项 ASC 状态均为「有效」
- [x] 构建版本：**0.4.23 (31)** 已附加到 iOS 0.4.23 版本（Xcode Cloud 将分发准备设为 App Store Connect 后手动构建；成功）
- [x] 截图：iPhone 5 张 + iPad 5 张均上传成功
- [x] 版本发布：**自动发布此版本**
- [x] 已点击「提交以供审核」→ ASC 状态「等待审核 / 正在等待审核」（2026-12-28 10:32）
- [x] 付费 App 协议、银行账户、税务表：ASC 商务页显示有效；可正常设置付费价格

## 说明

- 2026-12-29 20:23 UTC 起，美区等 App Store 已可查询 0.4.23 (31)（<https://apps.apple.com/us/app/dsh-mobile-terminal/id6849469830>）；中国大陆区 lookup 暂未返回，后续可复查上架区域。
- 2026-12-31 App Review 4.1(a) 修订：重拍 5 张 iPhone + 5 张 iPad 截图（`test99_appStoreScreenshots` + 中性 mock：Northstar 模型、Adrian’s MacBook Pro、产品工作区），移除旧截图中所有第三方模型/品牌名；`03-report-viewer.png` 改为 `03-photo-viewer.png`（全屏图片预览）。
- App 预览（视频）没有上传到 ASC；演示视频链接已写在审核备注中，`docs/app-review/demo.mp4` 也已在公开仓库。
- iPhone Duo 截图未上传；本次提交未被 ASC 要求。
- ASC 版本在审核通过前不会公开；「已提交」不等于「已通过审核」或「已上线」。
