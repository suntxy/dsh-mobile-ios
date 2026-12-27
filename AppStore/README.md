# App Store 上架材料 · dsh mobile

- 版本：iOS **0.4.23**，构建 **25**（修复 `CFBundleVersion` 未随构建递增的问题；`CFBundleVersion` 现由 `$(CURRENT_PROJECT_VERSION)` 生成）
- Bundle ID：`com.adriansunny.dshmobile`
- 定价：中国区基准 **¥8.00 买断**；全球 175 个店面可用；无 IAP / 订阅 / 广告
- 类别：开发者工具（主要）/ 效率（次要）

## 文件

| 文件 | 用途 |
|---|---|
| `metadata-zh-Hans.md` / `metadata-en-US.md` | 名称、副标题、推广文本、关键词、描述、此版本新增内容（已校验字符上限） |
| `review-notes.md` | App 审核信息备注（英文，含 Mac 主机依赖、配对步骤、权限说明与演示视频链接） |
| `app-privacy-plan.md` | App 隐私问卷 →「不收集数据」及依据 |
| `age-rating-plan.md` | 年龄分级问卷逐项答案（预期 4+） |
| `pricing-availability-plan.md` | ¥8 买断 + 全球市场设置 |
| `../../docs/app-review/demo.mp4` | App Review 演示视频（原型/本地测试主机，模拟器录制） |
| `screenshots/` | App Store 截图（iPhone 6.9" 1320×2868；iPad 13" 2064×2752） |

## 公开 URL（已推送到公开仓库 main）

- 隐私政策：<https://github.com/suntxy/dsh-mobile-ios/blob/main/PRIVACY.md>
- 支持页面：<https://github.com/suntxy/dsh-mobile-ios/blob/main/SUPPORT.md>
- 营销页：<https://github.com/suntxy/dsh-mobile-ios>
- 问题反馈：<https://github.com/suntxy/dsh-mobile-ios/issues>

## 提交前检查

- [ ] App Store Connect 已登录（需用户本人完成 Apple ID / 双重认证）
- [ ] Paid Apps Agreement / 税务 / 银行信息已生效（否则只能免费）
- [ ] App 记录、Bundle ID 与 Xcode Cloud 构建 0.4.23 (25) 已就绪
- [ ] 隐私政策与支持 URL 公网可访问（返回 200）
- [ ] 截图已上传并保存到各设备尺寸
- [ ] 审核联系人姓名、电话、邮箱已确认（ASC 中可能已有）
