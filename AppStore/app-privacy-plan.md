# App 隐私「营养标签」填写方案

> 位置：App Store Connect → App 隐私。基于 `DshMobile/PrivacyInfo.xcprivacy` 与代码审计（无第三方 SDK、无分析/崩溃上报、无开发者服务器）。

## 结论

- **是否收集数据？ → 否（No, we do not collect data）**
- **用于跟踪用户？ → 否（No）**
- 数据类别：**不勾选任何类别**（不收集）
- 最终标签：**「不收集数据 / Data Not Collected」**

## 依据

- `PrivacyInfo.xcprivacy`：`NSPrivacyTracking=false`、`NSPrivacyTrackingDomains=[]`、`NSPrivacyCollectedDataTypes=[]`；仅声明 `UserDefaults` 的 required-reason API（CA92.1）。
- 全仓库 Swift 代码无 Firebase / Sentry / Mixpanel / Amplitude / 广告 / 统计埋点；无外部上报域名。
- `APIClient` / `StreamClient` 只连接用户配对/配置的 Mac 主机（局域网地址或用户自己的 Tailscale 地址）；没有开发者后端。
- 配对令牌存 Keychain；设置与通知偏好存 `UserDefaults`；会话、文件、附件、语音仅在设备本地/内存/临时目录处理。
- 语音：支持时优先 `requiresOnDeviceRecognition`，否则交系统 Speech 框架；开发者不接收音频。
- Tailscale 仅在用户主动使用自己的 tailnet 时作为网络层；属用户选择的基础设施，不是开发者收集数据。

## 填写注意

- App Store Connect 的 App 隐私问卷若询问「Do you or your third-party partners collect data from this app?」选择 **No**。
- 不启用 ATT（App Tracking Transparency）提示；App 无追踪。
- 隐私政策 URL：`https://github.com/suntxy/dsh-mobile-ios/blob/main/PRIVACY.md`
- 若后续新增统计/崩溃/云同步，应更新隐私清单与本方案后再提交。
