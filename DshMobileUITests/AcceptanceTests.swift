import XCTest

/// End-to-end acceptance tests for the iOS client against `dsh-mobile-gateway`'s mock host.
///
/// The mock gateway must be listening on `127.0.0.1:30800` and expose loopback admin routes
/// (`/mobile-api/v1/admin/...`), which the simulator can reach directly.
final class AcceptanceTests: XCTestCase {
    let app = XCUIApplication()
    let base = "http://127.0.0.1:30800/mobile-api/v1"
    let defaultTitle = "write report"

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // MARK: - HTTP helpers (loopback admin)

    struct HTTP {
        var status = 0
        var json: [String: Any]?
        var text = ""
    }

    @discardableResult
    func call(_ method: String, _ path: String, _ body: [String: Any]? = nil) -> HTTP {
        var out = HTTP()
        guard let url = URL(string: base + path) else { return out }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 6
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            if let http = resp as? HTTPURLResponse { out.status = http.statusCode }
            if let data {
                out.text = String(data: data, encoding: .utf8) ?? ""
                out.json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 8)
        return out
    }

    func activityItems(_ limit: Int = 40) -> [[String: Any]] {
        let r = call("GET", "/admin/activity?limit=\(limit)")
        return r.json?["items"] as? [[String: Any]] ?? []
    }

    func latestDeviceId() -> String? {
        let r = call("GET", "/admin/devices")
        let devices = r.json?["devices"] as? [[String: Any]] ?? []
        let sorted = devices.sorted { ($0["createdAt"] as? Double ?? 0) < ($1["createdAt"] as? Double ?? 0) }
        return sorted.last?["deviceId"] as? String
    }

    func patchPermissions(_ did: String, _ perms: [String: Any]) {
        let r = call("PATCH", "/admin/devices/\(did)", ["permissions": perms])
        XCTAssertEqual(r.status, 200, "PATCH permissions failed: \(r.text)")
    }

    // MARK: - UI helpers

    func attach(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    @discardableResult
    func waitFor(_ e: XCUIElement, _ timeout: TimeInterval = 12, _ what: String = "", file: StaticString = #filePath, line: UInt = #line) -> Bool {
        if e.waitForExistence(timeout: timeout) { return true }
        XCTFail("未找到元素：\(what.isEmpty ? String(describing: e) : what)", file: file, line: line)
        return false
    }

    func field(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func button(_ id: String) -> XCUIElement {
        app.buttons.matching(identifier: id).firstMatch
    }

    func text(containing s: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", s)).firstMatch
    }

    func launch(reset: Bool = false, extra: [String] = []) {
        // -uitest-static disables infinite animations so accessibility idle checks don't hang.
        app.launchArguments = (reset ? ["-uitest-reset"] : []) + ["-uitest-static"] + extra
        app.launch()
    }

    /// Every test starts from a clean install: wipe keychain token, pair with a fresh code, land on Home.
    @discardableResult
    func launchAndPair(reset: Bool = true) -> TimeInterval {
        launch(reset: reset)
        waitFor(field("pair.host"), 15, "配对页")
        let secs = pairDevice()
        sleep(1)
        return secs
    }

    func dismissKeyboardIfNeeded() {
        let done = app.toolbars.buttons["keyboard.done"]
        if done.exists && done.isHittable { done.tap(); return }
        let alt = app.buttons["keyboard.done"]
        if alt.exists && alt.isHittable { alt.tap() }
    }

    /// Pair with a fresh code from the admin API; returns elapsed seconds until Home appears.
    @discardableResult
    func pairDevice() -> TimeInterval {
        let start = Date()
        let r = call("POST", "/admin/pair/begin", [:])
        let code = r.json?["code"] as? String ?? ""
        let host = r.json?["publicOrigin"] as? String ?? "http://127.0.0.1:30800"
        XCTAssertEqual(code.count, 6, "配对码应为 6 位: \(r.text)")

        let hostField = field("pair.host")
        waitFor(hostField, 15, "主机地址输入框")
        hostField.tap()
        hostField.typeText(host)

        let codeField = field("pair.code")
        codeField.tap()
        codeField.typeText(code)
        dismissKeyboardIfNeeded()

        let submit = button("pair.submit")
        if !submit.isHittable { app.swipeUp() }
        waitFor(submit, 5, "连接并配对按钮")
        submit.tap()

        waitFor(field("home.input"), 25, "配对后进入主页")
        return Date().timeIntervalSince(start)
    }

    func openSessionFromHome(_ title: String = "write report") {
        let row = app.staticTexts[title].firstMatch
        waitFor(row, 12, "主页会话行 \(title)")
        row.tap()
        waitFor(button("timeline.back"), 12, "时间线")
        waitFor(field("composer.input"), 8, "时间线输入框")
    }

    func sendInTimeline(_ s: String) {
        let input = field("composer.input")
        waitFor(input, 6, "时间线输入框")
        input.tap()
        input.typeText(s)
        let send = button("composer.send")
        waitFor(send, 4, "发送按钮")
        send.tap()
    }

    // MARK: - ① ② ④ ⑦ ⑧ ⑩

    func test01_pairHomeReportFlow() {
        launch(reset: true)
        waitFor(field("pair.host"), 15, "配对页")
        attach("01-pairing")

        let secs = pairDevice()
        XCTAssertLessThan(secs, 30, "① 配对耗时 \(String(format: "%.1f", secs))s 应小于 30s")
        // wait for sessions / workspace / models to arrive
        sleep(1)
        attach("02-home")

        // ② one sentence creates a session and streams
        let input = field("home.input")
        input.tap()
        input.typeText(defaultTitle)
        button("home.send").tap()
        waitFor(button("timeline.back"), 10, "② 新建会话后进入时间线")
        attach("03-timeline-running")

        // ④ inline approval card, no modal
        waitFor(button("approve.allow"), 18, "④ 内联确认卡")
        XCTAssertTrue(text(containing: "单击即生效 · 不弹二次确认").exists, "确认卡应说明单击即生效")
        XCTAssertFalse(app.alerts.firstMatch.exists, "④ 不应出现系统弹窗")
        attach("04-inline-approval")

        // ⑩ double tap → still only one decision recorded
        let allowsBefore = activityItems(80).filter { ($0["action"] as? String) == "allow" }.count
        button("approve.allow").doubleTap()

        XCTAssertTrue(text(containing: "报告已写入").waitForExistence(timeout: 20), "② 流式输出应完成并出现最终文案")
        attach("05-auto-or-approved-done")

        // ⑦ decision trace + exit code
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "tool.decisionTrace").firstMatch.waitForExistence(timeout: 8), "④ 决策留痕")
        XCTAssertTrue(text(containing: "已允许一次").exists, "④ 留痕显示已允许一次")
        XCTAssertTrue(app.staticTexts["exit 0"].waitForExistence(timeout: 6), "⑦ 工具卡显示 exit code")
        XCTAssertTrue(text(containing: "42 ms").exists || text(containing: " ms").exists, "⑦ 工具卡显示耗时")

        // ⑧ result file chip
        let chip = button("fileChip.report.md")
        waitFor(chip, 8, "⑧ 结果文件 chip")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "files.card").firstMatch.exists, "⑧ 结果文件卡片")
        attach("04b-done-with-chip")

        // ⑩ server-side single decision for this session
        let allowsAfter = activityItems(80).filter { ($0["action"] as? String) == "allow" }.count
        XCTAssertEqual(allowsAfter - allowsBefore, 1, "⑩ 双击允许只应新增一条 allow 留痕，实际新增 \(allowsAfter - allowsBefore) 条")

        // ⑧ open result file content
        chip.tap()
        XCTAssertTrue(text(containing: "任务报告").waitForExistence(timeout: 10), "⑧ 结果文件内容查看")
        attach("07-file-report")
        if app.navigationBars.buttons.firstMatch.exists {
            app.navigationBars.buttons.firstMatch.tap()
        }
        waitFor(button("viewer.back"), 8, "文件查看器")
        attach("07b-file-tree")
        button("viewer.back").tap()
        waitFor(field("composer.input"), 8, "回到时间线")
    }

    // MARK: - ⑥ ⑨ ⑦⑧ file/results views

    func test02_resultFilesChangesAndPill() {
        launchAndPair()
        openSessionFromHome()

        // Second turn with allow_session
        sendInTimeline("status check")
        waitFor(button("approve.allowSession"), 18, "审批卡（会话允许）")
        button("approve.allowSession").tap()
        XCTAssertTrue(text(containing: "执行完成").waitForExistence(timeout: 20), "第二轮完成")
        sleep(1)
        attach("05b-allow-session-done")

        // ⑨ scroll away from bottom → floating pill → tap back to bottom
        let scroll = app.scrollViews.firstMatch
        scroll.swipeDown()
        scroll.swipeDown()
        let pill = button("timeline.floatingPill")
        if pill.waitForExistence(timeout: 5) {
            attach("09-floating-pill")
            pill.tap()
        } else {
            XCTFail("⑨ 上滑离开底部后应出现回底浮条")
        }
        sleep(1)

        // ⑦ tool result viewer
        let open = app.buttons.matching(identifier: "tool.openResult")
        XCTAssertGreaterThan(open.count, 0, "⑦ 工具卡应有查看完整输出入口")
        open.element(boundBy: open.count - 1).tap()
        XCTAssertTrue(text(containing: "total 24").waitForExistence(timeout: 10), "⑦ 结果查看器显示行号输出")
        attach("06-result-viewer")
        waitFor(button("viewer.back"), 5, "结果查看器返回")
        button("viewer.back").tap()
        waitFor(field("composer.input"), 8, "回到时间线")

        // FileViewer tabs via session menu
        let menu = app.buttons["会话菜单"]
        waitFor(menu, 6, "会话菜单")
        menu.tap()
        let entry = app.buttons["结果文件与变更"]
        waitFor(entry, 6, "结果文件与变更")
        entry.tap()
        waitFor(button("viewer.back"), 10, "文件查看器")

        // 变更 tab
        waitFor(button("viewer.tab.变更"), 5, "变更分段")
        button("viewer.tab.变更").tap()
        sleep(2)
        attach("08-changes")

        // 文件 tab
        button("viewer.tab.文件").tap()
        let readme = button("fileNode.README.md")
        if readme.waitForExistence(timeout: 10) {
            attach("07c-files-tree")
            readme.tap()
            XCTAssertTrue(text(containing: "dsh mobile mock workspace").waitForExistence(timeout: 10), "文件内容（Markdown 渲染）")
            attach("07d-file-readme")
            if app.navigationBars.buttons.firstMatch.exists {
                app.navigationBars.buttons.firstMatch.tap()
            }
        } else {
            XCTFail("文件 tab 应列出 README.md")
        }

        // 结果 tab
        waitFor(button("viewer.tab.结果"), 5, "结果分段")
        button("viewer.tab.结果").tap()
        let anyResult = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'resultRow.'")).firstMatch
        if anyResult.waitForExistence(timeout: 10) {
            attach("06b-results-list")
        } else {
            XCTFail("结果分段应列出工具结果")
        }
        button("viewer.back").tap()
        waitFor(field("composer.input"), 8, "回到时间线")
    }

    // MARK: - ③ ⑤ ⑥

    func test03_autoModeSteerLockAndDeny() {
        launchAndPair()
        guard let did = latestDeviceId() else { XCTFail("无设备"); return }
        patchPermissions(did, ["allowToggleAuto": true, "followHost": true, "readOnly": false])
        // let the app pick up changed capabilities (foreground refresh)
        XCUIDevice.shared.press(.home)
        sleep(1)
        app.activate()
        waitFor(field("home.input"), 10, "主页恢复")
        sleep(2)
        // fresh session: earlier tests may have switched an old session to auto (allow_session),
        // so create our own via one sentence from Home (triggers an approval under ask mode).
        let homeInput = field("home.input")
        homeInput.tap()
        homeInput.typeText("hello")
        button("home.send").tap()
        waitFor(button("timeline.back"), 10, "新建会话后进入时间线")
        sleep(1)

        // ⑥ toggle to auto
        let capsule = button("mode.capsule")
        waitFor(capsule, 6, "模式胶囊")
        XCTAssertTrue(capsule.label.contains("逐次确认"), "初始应为逐次确认，实际：\(capsule.label)")
        attach("06-mode-ask")
        capsule.tap()
        XCTAssertTrue(text(containing: "已切到免确认").waitForExistence(timeout: 8), "⑥ 切到免确认应有 toast")
        sleep(2)
        XCTAssertTrue(capsule.label.contains("免确认"), "⑥ 胶囊应显示免确认，实际：\(capsule.label)")
        attach("06-mode-auto")

        // ⑤ auto run without reminder + ③ interject while running
        sendInTimeline("slow task")
        let input = field("composer.input")
        input.tap()
        input.typeText("more")
        button("composer.send").tap()
        XCTAssertTrue(text(containing: "已插话").waitForExistence(timeout: 6), "③ 运行中发送应提示已插话")
        attach("03-steer-toast")

        XCTAssertTrue(text(containing: "自动通过 · 未提醒").waitForExistence(timeout: 20), "⑤ 宿主 auto 直接运行并显示未提醒标签")
        XCTAssertFalse(button("approve.allow").exists, "⑤ 免确认下不应出现确认卡")
        sleep(1)
        attach("05-auto-no-reminder")

        // toggle back to ask
        capsule.tap()
        XCTAssertTrue(text(containing: "已切到逐次确认").waitForExistence(timeout: 8), "切回逐次确认")
        sleep(1)

        // deny path
        sendInTimeline("fail test")
        waitFor(button("approve.deny"), 18, "拒绝按钮")
        button("approve.deny").tap()
        XCTAssertTrue(text(containing: "操作被用户拒绝").waitForExistence(timeout: 20), "拒绝后工具结果输出")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "tool.decisionTrace").firstMatch.exists, "拒绝决策留痕")
        XCTAssertFalse(button("approve.allow").exists, "拒绝后确认卡应消失")
        sleep(1)
        attach("04c-denied")

        // ⑥ desktop turns off "allow phone to toggle auto" → capsule locked (read-only)
        patchPermissions(did, ["allowToggleAuto": false])
        sleep(2)
        XCTAssertTrue(capsule.label.contains("逐次确认"), "⑥ 关闭切换权限后应强制逐次确认")
        capsule.tap()
        XCTAssertTrue(text(containing: "桌面端未允许切换免确认").waitForExistence(timeout: 5), "⑥ 锁定后点按仅提示")
        attach("06-mode-locked")

        // restore for later tests
        patchPermissions(did, ["allowToggleAuto": true])
        sleep(1)
    }

    // MARK: - Settings / Jobs / foreground resume

    func test04_settingsJobsAndForeground() {
        launchAndPair()

        // Settings
        button("home.settings").tap()
        waitFor(button("settings.back"), 10, "设置页")
        XCTAssertTrue(text(containing: "已配对设备").waitForExistence(timeout: 8), "设置页设备列表")
        XCTAssertTrue(text(containing: "免确认模式跟随桌面端").exists, "设置页审批说明")

        // 0.4.1 connection channels: LAN / Tailscale status + actionable hints
        XCTAssertTrue(text(containing: "连接通道").waitForExistence(timeout: 8), "设置页连接通道卡片")
        let lanStatus = field("settings.channel.lan.status")
        XCTAssertTrue(lanStatus.waitForExistence(timeout: 10), "局域网通道状态")
        XCTAssertTrue(lanStatus.label.contains("已关闭"), "mock（DSH_MOBILE_LAN=0）下局域网应显示已关闭，实际：\(lanStatus.label)")
        let tsStatus = field("settings.channel.tailscale.status")
        XCTAssertTrue(tsStatus.waitForExistence(timeout: 10), "Tailscale 通道状态")
        XCTAssertTrue(tsStatus.label.contains("通道就绪") || tsStatus.label.contains("已连接") || tsStatus.label.contains("待连接"), "Tailscale 通道状态可读，实际：\(tsStatus.label)")
        let loopStatus = field("settings.channel.loopback.status")
        XCTAssertTrue(loopStatus.waitForExistence(timeout: 10), "本机回环通道状态")
        XCTAssertTrue(loopStatus.label.contains("已连接"), "模拟器经回环已连接，实际：\(loopStatus.label)")
        XCTAssertTrue(field("settings.recheckChannels").exists, "重新检测通道按钮")
        let lanHints = field("settings.channel.lan.hints")
        XCTAssertTrue(lanHints.waitForExistence(timeout: 8), "局域网关闭提示")
        XCTAssertTrue(lanHints.label.contains("lanEnabled") || lanHints.label.contains("局域网直连已关闭"), "局域网提示应说明如何开启：\(lanHints.label)")
        let tsHints = field("settings.channel.tailscale.hints")
        XCTAssertTrue(tsHints.waitForExistence(timeout: 8), "Tailscale 待连接提示")
        XCTAssertTrue(tsHints.label.contains("Tailscale") || tsHints.label.contains("tailnet"), "Tailscale 提示应给出操作指引：\(tsHints.label)")
        attach("10-settings-channels")

        // rename this device
        button("settings.renameDevice").tap()
        let nameField = field("settings.nameField")
        waitFor(nameField, 5, "设备名输入框")
        nameField.tap()
        nameField.typeText(" X")
        dismissKeyboardIfNeeded()
        let save = app.buttons["保存"].firstMatch
        if save.exists { save.tap() }
        XCTAssertTrue(text(containing: "设备名称已更新").waitForExistence(timeout: 8), "设备改名成功")
        sleep(1)
        attach("10b-settings-renamed")

        // scroll to bottom for danger zone
        app.scrollViews.firstMatch.swipeUp()
        app.scrollViews.firstMatch.swipeUp()
        sleep(1)
        attach("10c-settings-bottom")
        button("settings.back").tap()
        waitFor(field("home.input"), 8, "返回主页")

        // 09 command palette: typing "/" floats the palette above the composer.
        // Create our own session so this test does not depend on test01's history.
        let homeInput = field("home.input")
        waitFor(homeInput, 8, "主页输入框")
        homeInput.tap()
        homeInput.typeText("hello")
        button("home.send").tap()
        waitFor(button("timeline.back"), 10, "新建会话后进入时间线")
        let cin = field("composer.input")
        waitFor(cin, 6, "时间线输入框")
        cin.tap()
        cin.typeText("/")
        XCTAssertTrue(text(containing: "命令与技能").waitForExistence(timeout: 6), "09 输入 / 应弹出命令面板")
        sleep(1)
        attach("09-command-palette")
        cin.typeText(XCUIKeyboardKey.delete.rawValue)
        dismissKeyboardIfNeeded()
        sleep(1)

        // Jobs & terminals
        let menu = app.buttons["会话菜单"]
        waitFor(menu, 6, "会话菜单")
        menu.tap()
        let jobsItem = app.buttons["任务与终端"]
        waitFor(jobsItem, 6, "任务与终端入口")
        jobsItem.tap()
        waitFor(button("jobs.back"), 10, "任务与终端页")
        XCTAssertTrue(text(containing: "后台任务").waitForExistence(timeout: 8), "任务列表")
        XCTAssertTrue(text(containing: "终端会话").exists, "终端列表")
        attach("12-jobs")
        button("jobs.back").tap()
        waitFor(field("composer.input"), 8, "回到时间线")
        button("timeline.back").tap()
        waitFor(field("home.input"), 8, "回到主页")

        // background → foreground resync
        XCUIDevice.shared.press(.home)
        sleep(4)
        app.activate()
        waitFor(field("home.input"), 12, "回前台后恢复主页")
        sleep(1)
        attach("13-foreground")
    }

    // MARK: - 文件预览：代码高亮 / 媒体播放 / 大图与上限（0.4.2–0.4.3）

    /// From the timeline: session menu → 结果文件与变更 → 文件 tab.
    func openViewerFilesTab() {
        let existing = app.staticTexts[defaultTitle].firstMatch
        if existing.waitForExistence(timeout: 6) {
            openSessionFromHome()
        } else {
            // Fresh mock state (single-test run): create a session first.
            let input = field("home.input")
            waitFor(input, 10, "主页输入框")
            input.tap()
            input.typeText(defaultTitle)
            button("home.send").tap()
            waitFor(button("timeline.back"), 12, "新建会话后进入时间线")
            waitFor(field("composer.input"), 8, "时间线输入框")
        }
        let menu = app.buttons["会话菜单"]
        waitFor(menu, 6, "会话菜单")
        menu.tap()
        let entry = app.buttons["结果文件与变更"]
        waitFor(entry, 6, "结果文件与变更")
        entry.tap()
        waitFor(button("viewer.back"), 10, "文件查看器")
        waitFor(button("viewer.tab.文件"), 5, "文件分段")
        button("viewer.tab.文件").tap()
        let samples = button("fileNode.samples")
        waitFor(samples, 10, "samples 目录")
        samples.tap()
        sleep(1)
    }

    func backToFileList() {
        let back = app.navigationBars.buttons.firstMatch
        if back.waitForExistence(timeout: 4) { back.tap() }
        sleep(1)
    }

    /// Polls the media time label until playback advances past 00:00.
    func waitPlaybackAdvanced(_ time: XCUIElement, _ timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let label = time.label
            if label.contains("/"), !label.hasPrefix("00:00 /") { return true }
            usleep(200_000)
        }
        return false
    }

    func test06_filePreviewMediaAndCodeHighlight() {
        launchAndPair()
        openViewerFilesTab()

        // --- Code syntax highlighting (Swift / Python / Shell / JSON) ---
        for (file, lang, shot) in [
            ("demo.swift", "Swift", "16-code-swift"),
            ("demo.py", "Python", "16-code-python"),
            ("deploy.sh", "Shell", "16-code-shell"),
            ("demo.json", "JSON", "16-code-json"),
            ("config.yaml", "YAML", "16-code-yaml"),
        ] {
            let node = button("fileNode.\(file)")
            waitFor(node, 8, "文件 \(file)")
            node.tap()
            XCTAssertTrue(field("code.lines").waitForExistence(timeout: 12), "\(file) 应以语法高亮方式渲染代码行")
            XCTAssertTrue(app.staticTexts[lang].waitForExistence(timeout: 8), "\(file) 头部应显示语言标签 \(lang)")
            XCTAssertTrue(text(containing: "只读").exists, "\(file) 头部保留只读标识")
            if file == "demo.json" {
                // Regression: negative JSON numbers used to spin the highlighter in an infinite loop.
                XCTAssertTrue(text(containing: "-12").waitForExistence(timeout: 6), "JSON 负数字段应正常渲染（不能卡死）")
                XCTAssertTrue(text(containing: "-0.75").exists, "JSON 负小数应正常渲染")
            }
            if file == "config.yaml" {
                XCTAssertTrue(text(containing: "-12").waitForExistence(timeout: 6), "YAML 负数应正常渲染")
                XCTAssertTrue(text(containing: "-0.75").exists, "YAML 负小数应正常渲染")
            }
            sleep(1)
            attach(shot)
            backToFileList()
        }

        // --- Unsupported media container: clear fallback page with share entry ---
        let flv = button("fileNode.legacy.flv")
        waitFor(flv, 8, "legacy.flv")
        flv.tap()
        XCTAssertTrue(field("media.unsupported.title").waitForExistence(timeout: 12), "不支持的媒体应展示提示页")
        XCTAssertTrue(field("media.unsupported.share").exists, "不支持媒体页应提供分享入口")
        XCTAssertTrue(text(containing: "不支持的媒体格式").exists, "头部显示不支持的媒体格式标签")
        sleep(1)
        attach("20-media-unsupported")
        backToFileList()

        // --- Video: AVKit in-app streaming playback (Range) ---
        let mp4 = button("fileNode.demo.mp4")
        waitFor(mp4, 8, "demo.mp4")
        mp4.tap()
        waitFor(button("media.transportToggle"), 12, "视频播放控制条")
        let vTime = field("media.time")
        waitFor(vTime, 12, "视频播放时间")
        XCTAssertTrue(text(containing: "视频").exists, "视频文件显示类型标签")
        XCTAssertTrue(text(containing: "边下边播").exists, "视频页说明按需 Range 流式播放")
        let vPlay = button("media.playPause")
        waitFor(vPlay, 20, "视频大播放按钮（就绪）")
        sleep(1)
        attach("17-video-ready")
        vPlay.tap()
        XCTAssertTrue(waitPlaybackAdvanced(vTime), "点击播放后播放时间应推进，实际：\(vTime.label)")
        attach("17-video-playing")
        // Pause through the transport bar, then seek with the scrubber.
        button("media.transportToggle").tap()
        sleep(1)
        let scrubber = app.sliders["media.scrubber"]
        if scrubber.exists && scrubber.isEnabled {
            scrubber.adjust(toNormalizedSliderPosition: 0.6)
            sleep(1)
            attach("17-video-seeked")
        }
        backToFileList()

        // --- Audio: in-app player with artwork / scrubber ---
        let mp3 = button("fileNode.demo.mp3")
        waitFor(mp3, 8, "demo.mp3")
        mp3.tap()
        let aPlay = button("media.playPause")
        waitFor(aPlay, 15, "音频播放按钮")
        let aTime = field("media.time")
        waitFor(aTime, 12, "音频播放时间")
        XCTAssertTrue(text(containing: "流式播放").exists, "音频页显示流式播放标签")
        sleep(1)
        attach("18-audio-ready")
        aPlay.tap()
        XCTAssertTrue(waitPlaybackAdvanced(aTime), "音频播放后时间应推进，实际：\(aTime.label)")
        attach("18-audio-playing")
        if aPlay.exists { aPlay.tap() }
        sleep(1)
        backToFileList()

        // --- Large image: downsampled in-app preview with zoom hint ---
        let png = button("fileNode.photo.png")
        waitFor(png, 8, "photo.png")
        png.tap()
        XCTAssertTrue(field("file.image").waitForExistence(timeout: 20), "大图预览应显示图片")
        XCTAssertFalse(field("file.limit.title").exists, "25MB 上限内的大图应正常预览")
        sleep(1)
        attach("18b-large-image")
    }

    func test07_previewLimitFallback() {
        // Shrink the image/PDF/HTML preview cap to 50 KB so the 91 KB fixture triggers the limit page.
        launch(reset: true, extra: ["-uitest-preview-limit-kb", "50"])
        waitFor(field("pair.host"), 15, "配对页")
        pairDevice()
        sleep(1)
        openViewerFilesTab()

        let png = button("fileNode.photo.png")
        waitFor(png, 8, "photo.png")
        png.tap()
        XCTAssertTrue(field("file.limit.title").waitForExistence(timeout: 15), "超出上限应展示限额提示页，而不是整份下载")
        let detail = field("file.limit.detail")
        XCTAssertTrue(detail.waitForExistence(timeout: 6), "限额页应有详细说明")
        XCTAssertTrue(detail.label.contains("50.0 KB"), "限额说明应给出上限值，实际：\(detail.label)")
        XCTAssertTrue(detail.label.contains("超出") || detail.label.contains("超过"), "限额说明应说明超出上限：\(detail.label)")
        let shareBtn = button("file.limit.share")
        XCTAssertTrue(shareBtn.waitForExistence(timeout: 6), "限额页应提供分享文件入口（流式落盘）")
        XCTAssertFalse(field("file.image").exists, "超限图片不应被整份加载到内存")
        sleep(1)
        attach("19-preview-limit-photo")

        // HTML and PDF share the same cap and limit page.
        backToFileList()
        let htmlFile = button("fileNode.big.html")
        waitFor(htmlFile, 8, "big.html")
        htmlFile.tap()
        XCTAssertTrue(field("file.limit.title").waitForExistence(timeout: 15), "超限 HTML 应展示限额页")
        let htmlDetail = field("file.limit.detail")
        XCTAssertTrue(htmlDetail.waitForExistence(timeout: 6), "HTML 限额页应有说明")
        XCTAssertTrue(htmlDetail.label.contains("HTML") && htmlDetail.label.contains("50.0 KB"), "HTML 限额说明应标明类型与上限，实际：\(htmlDetail.label)")
        sleep(1)
        attach("19c-limit-html")
        backToFileList()
        let pdfFile = button("fileNode.big.pdf")
        waitFor(pdfFile, 8, "big.pdf")
        pdfFile.tap()
        XCTAssertTrue(field("file.limit.title").waitForExistence(timeout: 15), "超限 PDF 应展示限额页")
        let pdfDetail = field("file.limit.detail")
        XCTAssertTrue(pdfDetail.waitForExistence(timeout: 6), "PDF 限额页应有说明")
        XCTAssertTrue(pdfDetail.label.contains("PDF") && pdfDetail.label.contains("50.0 KB"), "PDF 限额说明应标明类型与上限，实际：\(pdfDetail.label)")
        sleep(1)
        attach("19d-limit-pdf")
        backToFileList()

        // Text/code files are still previewed under the same override.
        let swiftFile = button("fileNode.demo.swift")
        waitFor(swiftFile, 8, "demo.swift")
        swiftFile.tap()
        XCTAssertTrue(field("code.lines").waitForExistence(timeout: 12), "文本类文件不受图片上限影响")
        XCTAssertFalse(field("file.limit.title").exists, "demo.swift 不应触发限额页")
        attach("19b-limit-text-unaffected")
    }

    // MARK: - ⑭ revocation (destructive: wipes devices)

    func test09_revokedDeviceSignedOut() {
        launchAndPair()
        let r = call("POST", "/admin/devices/revoke-all", [:])
        XCTAssertEqual(r.status, 200, "revoke-all: \(r.text)")
        waitFor(field("pair.host"), 10, "⑭ 吊销后回到配对页")
        XCTAssertTrue(text(containing: "吊销").waitForExistence(timeout: 5) || text(containing: "重新配对").exists, "⑭ 吊销提示")
        attach("14-revoked")
    }

    // MARK: - ⑬ background >5 min → foreground resync

    func test10_longBackgroundResume() {
        launchAndPair()
        guard let did = latestDeviceId() else { XCTFail("无设备"); return }
        patchPermissions(did, ["allowToggleAuto": true, "followHost": true, "readOnly": false])
        XCUIDevice.shared.press(.home)
        sleep(1)
        app.activate()
        waitFor(field("home.input"), 10, "主页恢复")
        sleep(2)

        let input = field("home.input")
        input.tap()
        input.typeText("hello")
        button("home.send").tap()
        waitFor(button("timeline.back"), 10, "新建会话后进入时间线")
        let capsule = button("mode.capsule")
        waitFor(capsule, 6, "模式胶囊")
        sleep(1)
        capsule.tap()
        XCTAssertTrue(text(containing: "已切到免确认").waitForExistence(timeout: 8), "先切到免确认，后台期间完成回复")

        sendInTimeline("slow task")
        // Background immediately: the slow turn completes on the host while iOS suspends the app.
        XCUIDevice.shared.press(.home)
        sleep(305)
        app.activate()
        waitFor(button("timeline.back"), 15, "回前台仍停留时间线")
        XCTAssertTrue(text(containing: "执行完成").waitForExistence(timeout: 20), "⑬ 回前台后补齐后台期间完成的回复")
        XCTAssertTrue(text(containing: "自动通过 · 未提醒").exists, "免确认工具卡保留自动通过标签")
        sleep(1)
        attach("13b-resume-after-5min")
    }

    // MARK: - ⑪ mode rollback + ⑮ offline error state (stops the mock host; run last)

    func test11_offlineModeRollbackAndOfflineView() {
        launchAndPair()
        guard let did = latestDeviceId() else { XCTFail("无设备"); return }
        patchPermissions(did, ["allowToggleAuto": true, "followHost": true, "readOnly": false])
        XCUIDevice.shared.press(.home)
        sleep(1)
        app.activate()
        waitFor(field("home.input"), 10, "主页恢复")
        sleep(2)

        let input = field("home.input")
        input.tap()
        input.typeText("hello")
        button("home.send").tap()
        waitFor(button("timeline.back"), 10, "新建会话后进入时间线")
        let capsule = button("mode.capsule")
        waitFor(capsule, 6, "模式胶囊")
        XCTAssertTrue(capsule.label.contains("逐次确认"), "初始逐次确认，实际：\(capsule.label)")

        // Inject a host-side mode-toggle failure → optimistic pill must roll back, UI must stay responsive.
        let injected = call("POST", "/admin/mock/fail-next-mode", [:])
        XCTAssertEqual(injected.status, 200, "fail-next-mode: \(injected.text)")
        capsule.tap()
        XCTAssertTrue(text(containing: "已回滚").waitForExistence(timeout: 10), "⑪ 切换失败应提示已回滚")
        XCTAssertTrue(capsule.label.contains("逐次确认"), "⑪ 回滚后胶囊应恢复逐次确认，实际：\(capsule.label)")
        sleep(1)
        attach("11-mode-rollback")

        // Retry succeeds: busy flag released, no stuck spinner.
        capsule.tap()
        XCTAssertTrue(text(containing: "已切到免确认").waitForExistence(timeout: 8), "⑪ 回滚后再次切换应成功")
        sleep(1)
        attach("11-mode-retry-ok")

        // Drop the host entirely, then relaunch with stored credentials → explicit offline screen.
        call("POST", "/admin/mock/shutdown", [:])
        sleep(1)
        app.terminate()
        launch(reset: false)
        XCTAssertTrue(app.staticTexts["无法连接主机"].waitForExistence(timeout: 25), "⑮ 主机不可达应显示明确错误态")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '重试连接'")).firstMatch.exists, "⑮ 离线态提供重试按钮")
        XCTAssertTrue(text(containing: "Tailscale").exists, "⑮ 离线态给出排查清单")
        attach("15-offline-host-down")
    }

    // MARK: - Appearance settings (font size + language)

    func waitValue(_ el: XCUIElement, _ expected: String, _ timeout: TimeInterval = 6) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if ((el.value as? String) ?? "") == expected { return true }
            usleep(150_000)
        }
        return ((el.value as? String) ?? "") == expected
    }

    func test05_appearanceSettings() {
        launchAndPair()

        button("home.settings").tap()
        waitFor(button("settings.back"), 10, "设置页")
        XCTAssertTrue(text(containing: "显示与语言").waitForExistence(timeout: 8), "设置页显示与语言卡片")

        // Font size: 小 / 中 / 大, default 中
        let small = button("settings.fontSize.small")
        let medium = button("settings.fontSize.medium")
        let large = button("settings.fontSize.large")
        waitFor(small, 5, "小字号")
        XCTAssertTrue(medium.exists && large.exists, "字号三档齐全")
        XCTAssertTrue(waitValue(medium, "已选择"), "默认中档，实际：\((medium.value as? String) ?? "nil")")
        XCTAssertNotEqual((small.value as? String) ?? "", "已选择", "默认不选小")
        XCTAssertNotEqual((large.value as? String) ?? "", "已选择", "默认不选大")
        attach("12-font-medium")

        large.tap()
        XCTAssertTrue(waitValue(large, "已选择"), "选大后大档选中，实际：\((large.value as? String) ?? "nil")")
        XCTAssertNotEqual((medium.value as? String) ?? "", "已选择", "选大后中档取消选中")
        sleep(1)
        attach("12-font-large")

        small.tap()
        XCTAssertTrue(waitValue(small, "已选择"), "选小后小档选中")
        XCTAssertNotEqual((large.value as? String) ?? "", "已选择", "选小后大档取消选中")
        sleep(1)
        attach("12-font-small")

        medium.tap()
        XCTAssertTrue(waitValue(medium, "已选择"), "恢复中档")

        // Language: default follows system → zh-Hans on this simulator
        let langSystem = button("settings.language.system")
        let langEn = button("settings.language.en")
        waitFor(langSystem, 5, "语言选项")
        XCTAssertTrue(waitValue(langSystem, "已选择"), "默认跟随系统，实际：\((langSystem.value as? String) ?? "nil")")
        let current = field("settings.language.current")
        XCTAssertTrue(current.waitForExistence(timeout: 5), "当前语言说明")
        XCTAssertTrue(current.label.contains("简体中文") && current.label.contains("跟随系统"), "跟随系统应解析为简体中文，实际：\(current.label)")

        // Switch to English: whole settings page flips immediately
        langEn.tap()
        XCTAssertTrue(text(containing: "Display & Language").waitForExistence(timeout: 8), "切到 English 后界面文案变英文")
        XCTAssertTrue(text(containing: "Font Size").exists, "English 下字体大小标题")
        XCTAssertTrue(text(containing: "Language").exists, "English 下语言标题")
        XCTAssertTrue(waitValue(button("settings.language.en"), "Selected"), "English 选中态")
        XCTAssertTrue(waitValue(button("settings.fontSize.medium"), "Selected"), "切换语言后字号选中状态保留（仍为中档）")
        let currentEn = field("settings.language.current")
        XCTAssertTrue(currentEn.waitForExistence(timeout: 5), "English 当前语言说明")
        XCTAssertTrue(currentEn.label.contains("Current language") && currentEn.label.contains("English"), "English 生效，实际：\(currentEn.label)")
        XCTAssertTrue(button("settings.back").exists, "English 下返回按钮仍可用")
        sleep(1)
        attach("12-language-english")

        // Whole app follows the language: Home flips to English too
        button("settings.back").tap()
        waitFor(field("home.input"), 8, "返回主页")
        XCTAssertTrue(text(containing: "Sessions").waitForExistence(timeout: 8), "English 下主页标题变英文")
        sleep(1)
        attach("12-language-english-home")
        button("home.settings").tap()
        waitFor(button("settings.back"), 10, "回到设置页")
        XCTAssertTrue(text(containing: "Display & Language").waitForExistence(timeout: 8), "重新进入设置页仍为 English")

        // Switch to 简体中文 explicitly
        button("settings.language.zh").tap()
        XCTAssertTrue(text(containing: "显示与语言").waitForExistence(timeout: 8), "切到简体中文")
        let currentZh = field("settings.language.current")
        XCTAssertTrue(currentZh.waitForExistence(timeout: 5), "中文当前语言说明")
        XCTAssertTrue(currentZh.label.contains("当前语言") && currentZh.label.contains("简体中文"), "简体中文生效，实际：\(currentZh.label)")
        XCTAssertTrue(waitValue(button("settings.language.zh"), "已选择"), "简体中文选中态")
        sleep(1)
        attach("12-language-zh")

        // Back to follow system (default)
        button("settings.language.system").tap()
        XCTAssertTrue(text(containing: "显示与语言").waitForExistence(timeout: 8), "恢复跟随系统")
        let currentSys = field("settings.language.current")
        XCTAssertTrue(currentSys.waitForExistence(timeout: 5), "恢复后当前语言说明")
        XCTAssertTrue(currentSys.label.contains("简体中文（跟随系统）"), "恢复跟随系统，实际：\(currentSys.label)")
        XCTAssertTrue(waitValue(button("settings.language.system"), "已选择"), "跟随系统选中态")
        sleep(1)
        attach("12-language-system")

        // Persistence: pick non-default values (大 + English), relaunch without reset → kept
        button("settings.fontSize.large").tap()
        XCTAssertTrue(waitValue(button("settings.fontSize.large"), "已选择"), "选大档")
        button("settings.language.en").tap()
        XCTAssertTrue(text(containing: "Display & Language").waitForExistence(timeout: 8), "选 English")
        sleep(1)
        app.terminate()
        launch(reset: false)
        waitFor(text(containing: "Sessions"), 25, "重启后进入英文主页")
        button("home.settings").tap()
        waitFor(button("settings.back"), 10, "重启后设置页")
        XCTAssertTrue(waitValue(button("settings.fontSize.large"), "Selected"), "重启后字号仍为大档")
        XCTAssertTrue(waitValue(button("settings.language.en"), "Selected"), "重启后语言仍为 English")
        let currentPersisted = field("settings.language.current")
        XCTAssertTrue(currentPersisted.waitForExistence(timeout: 5), "重启后当前语言说明")
        XCTAssertTrue(currentPersisted.label.contains("English"), "重启后界面仍为 English，实际：\(currentPersisted.label)")
        attach("12-persisted-large-english")

        // Restore defaults (中 + 跟随系统) for later tests
        button("settings.fontSize.medium").tap()
        XCTAssertTrue(waitValue(button("settings.fontSize.medium"), "Selected"), "恢复中档")
        button("settings.language.system").tap()
        XCTAssertTrue(text(containing: "显示与语言").waitForExistence(timeout: 8), "恢复跟随系统")
        XCTAssertTrue(waitValue(button("settings.fontSize.medium"), "已选择"), "中档选中")
        XCTAssertTrue(waitValue(button("settings.language.system"), "已选择"), "跟随系统选中")
        let currentFinal = field("settings.language.current")
        XCTAssertTrue(currentFinal.waitForExistence(timeout: 5), "最终语言说明")
        XCTAssertTrue(currentFinal.label.contains("简体中文（跟随系统）"), "最终恢复默认，实际：\(currentFinal.label)")
        button("settings.back").tap()
        waitFor(field("home.input"), 8, "返回主页")
    }
}
