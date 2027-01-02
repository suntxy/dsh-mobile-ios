import XCTest
import UIKit

/// End-to-end acceptance tests for the iOS client against `dsh-mobile-gateway`'s mock host.
///
/// The mock gateway must be listening on `127.0.0.1:30800` and expose loopback admin routes
/// (`/mobile-api/v1/admin/...`), which the simulator can reach directly.
final class AcceptanceTests: XCTestCase {
    let app = XCUIApplication()
    let base = ProcessInfo.processInfo.environment["DSH_UITEST_BASE"] ?? "http://127.0.0.1:30800/mobile-api/v1"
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

    /// Edge swipe matching MainView's gesture: drag from the outer 34 pt inward.
    func edgeSwipeBack() {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.012, dy: 0.56))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.66, dy: 0.56))
        start.press(forDuration: 0.08, thenDragTo: end)
        usleep(450_000)
    }

    func edgeSwipeForward() {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.988, dy: 0.56))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.34, dy: 0.56))
        start.press(forDuration: 0.08, thenDragTo: end)
        usleep(450_000)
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
    func launchAndPair(reset: Bool = true, extra: [String] = []) -> TimeInterval {
        launch(reset: reset, extra: extra)
        waitFor(field("pair.host"), 15, "配对页")
        let secs = pairDevice()
        sleep(1)
        return secs
    }

    func dismissKeyboardIfNeeded() {
        let done = app.toolbars.buttons["keyboard.done"]
        if done.exists && done.isHittable { done.tap(); usleep(350_000); return }
        let alt = app.buttons["keyboard.done"]
        if alt.exists && alt.isHittable { alt.tap(); usleep(350_000); return }
        // Tapping a passive transcript element dismisses the keyboard (see TimelineView).
        if app.keyboards.count > 0 {
            let candidates: [XCUIElement] = [
                text(containing: "轮完成"),
                field("files.card"),
                field("timeline.userBubble"),
            ]
            for c in candidates where c.exists && c.isHittable {
                c.tap()
                usleep(450_000)
                if app.keyboards.count == 0 { return }
            }
        }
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
        // The first-run guide now precedes the form; scroll the host field into view first.
        XCTAssertTrue(scrollToHittable(hostField, maxSwipes: 6), "滚动到主机地址输入框")
        hostField.tap()
        hostField.typeText(host)
        dismissKeyboardIfNeeded()

        let codeField = field("pair.code")
        _ = scrollToHittable(codeField, maxSwipes: 5)
        codeField.tap()
        waitFor(codeField, 4, "配对码获得焦点")
        codeField.typeText(code)
        dismissKeyboardIfNeeded()

        let submit = button("pair.submit")
        if !submit.isHittable { app.swipeUp() }
        waitFor(submit, 5, "连接并配对按钮")
        submit.tap()

        // Pairing lands either on Home (no history) or directly on the most recent session.
        let arrived = waitForAny([field("composer.input"), field("home.input")], 25)
        XCTAssertTrue(arrived, "配对后进入主界面")
        return Date().timeIntervalSince(start)
    }

    /// Polls until any element in `els` exists.
    func waitForAny(_ els: [XCUIElement], _ timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            for e in els where e.exists { return true }
            usleep(150_000)
        }
        return els.contains { $0.exists }
    }

    /// The app opens the most recent session on launch; return to Home via the groups drawer.
    func ensureHome() {
        if !field("home.input").exists, field("composer.input").waitForExistence(timeout: 2) {
            // iPad: the persistent sidebar's New Session is the way back to Home.
            let padNew = button("pad.sidebar.newSession")
            if padNew.exists {
                usleep(350_000)
                padNew.tap()
            } else if button("timeline.newSession").waitForExistence(timeout: 3) {
                // iPhone: the timeline's top-bar + button closes the current session directly.
                let timelineNew = button("timeline.newSession")
                usleep(350_000)
                timelineNew.tap()
            } else {
                // Fallback for a session screen without the timeline top bar: drawer → +.
                let groups = button("groups.open")
                if groups.waitForExistence(timeout: 3) {
                    groups.tap()
                    let newBtn = button("groups.newSession")
                    if newBtn.waitForExistence(timeout: 4) {
                        usleep(1_200_000)
                        newBtn.tap()
                    }
                    _ = field("home.input").waitForExistence(timeout: 8)
                }
            }
        }
        waitFor(field("home.input"), 10, "主页输入框")
    }

    /// Scrolls the current page up until `el` becomes hittable (max `maxSwipes`).
    @discardableResult
    func scrollToHittable(_ el: XCUIElement, maxSwipes: Int = 8) -> Bool {
        func scrollSurface() -> XCUIElement {
            // While the process sheet is up, the presented sheet's scroll view is last in
            // the hierarchy; the timeline underneath is not the surface to drag.
            let count = app.scrollViews.count
            if button("process.sheet.close").exists, count > 0 {
                return app.scrollViews.element(boundBy: count - 1)
            }
            return app.scrollViews.firstMatch
        }
        var n = 0
        while !(el.exists && el.isHittable) && n < maxSwipes {
            let scroll = scrollSurface()
            if scroll.exists { scroll.swipeUp() } else { app.swipeUp() }
            usleep(250_000)
            n += 1
        }
        // Content already above the current sheet offset needs a downward drag.
        n = 0
        while !(el.exists && el.isHittable) && n < maxSwipes {
            let scroll = scrollSurface()
            if scroll.exists { scroll.swipeDown() } else { app.swipeDown() }
            usleep(250_000)
            n += 1
        }
        return el.exists && el.isHittable
    }

    /// Closes the compact-process sheet if it is open (used before interacting with the
    /// timeline or top-bar controls underneath).
    func closeProcessSheet() {
        let close = button("process.sheet.close")
        if close.waitForExistence(timeout: 2) && close.isHittable {
            close.tap()
            usleep(450_000)
        }
    }

    /// Opens the most recent compact process strip, enters its sheet and expands the last
    /// step row whose identifier starts with `prefix` (e.g. `step.tool.`). 0.4.11 moved step
    /// details out of the transcript into this small sheet; the sheet stays open so the caller
    /// can assert the details and then call `closeProcessSheet()`.
    @discardableResult
    func expandLastStep(_ prefix: String = "step.tool.", timeout: TimeInterval = 12) -> XCUIElement? {
        dismissKeyboardIfNeeded()
        closeProcessSheet()
        let headers = app.buttons.matching(identifier: "timeline.steps")
        let headerDeadline = Date().addingTimeInterval(timeout)
        while headers.count == 0 && Date() < headerDeadline { usleep(200_000) }
        if headers.count > 0 {
            let header = headers.element(boundBy: headers.count - 1)
            if !(header.exists && header.isHittable) { _ = scrollToHittable(header, maxSwipes: 5) }
            if header.exists && header.isHittable { header.tap() }
        }
        let close = button("process.sheet.close")
        if !close.waitForExistence(timeout: 4) { return nil }
        usleep(350_000)
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
        let deadline = Date().addingTimeInterval(timeout)
        while rows.count == 0 && Date() < deadline { usleep(200_000) }
        guard rows.count > 0 else { return nil }
        let row = rows.element(boundBy: rows.count - 1)
        if !(row.exists && row.isHittable) { _ = scrollToHittable(row, maxSwipes: 5) }
        if row.exists && row.isHittable {
            row.tap()
            usleep(450_000)
        }
        return row
    }

    /// Poll the permission capsule until it shows the host-confirmed preset label. A toast may
    /// be shorter than the XCUITest accessibility round-trip, so state is the stable assertion.
    func waitCapsuleLabel(_ expected: String, timeout: TimeInterval = 8) -> Bool {
        let capsule = button("mode.capsule")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if capsule.exists, capsule.label.contains(expected) { return true }
            usleep(200_000)
        }
        return capsule.exists && capsule.label.contains(expected)
    }

    /// Poll any element until its accessibility label contains `needle`.
    func waitLabelContains(_ el: XCUIElement, _ needle: String, timeout: TimeInterval = 8) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if el.exists, el.label.contains(needle) { return true }
            usleep(180_000)
        }
        return el.exists && el.label.contains(needle)
    }

    /// Choose one dsh permission preset from the permission menu. `确认启用完全权限？` /
    /// `确认启用自动审查（实验）？` pop the dsh-style risk acknowledgement sheet first.
    @discardableResult
    func selectPermissionPreset(_ label: String, confirmRisk: Bool = false,
                                file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let capsule = button("mode.capsule")
        if !capsule.waitForExistence(timeout: 8) {
            XCTFail("未找到权限预设控件", file: file, line: line); return false
        }
        capsule.tap()
        let item = app.buttons[label].firstMatch
        if !item.waitForExistence(timeout: 5) {
            XCTFail("权限预设菜单没有 \(label)", file: file, line: line); return false
        }
        item.tap()
        if confirmRisk {
            let ack = field("permission.confirm.ack")
            if !ack.waitForExistence(timeout: 5) {
                XCTFail("未出现 dsh 风险确认", file: file, line: line); return false
            }
            ack.tap()
            let enable = button("permission.confirm.enable")
            if !enable.waitForExistence(timeout: 4) {
                XCTFail("风险确认缺少启用按钮", file: file, line: line); return false
            }
            enable.tap()
        }
        return true
    }

    func openSessionFromHome(_ title: String = "write report") {
        ensureHome()
        let row = app.staticTexts[title].firstMatch
        waitFor(row, 12, "主页会话行 \(title)")
        if !row.isHittable { _ = scrollToHittable(row) }
        row.tap()
        waitFor(field("composer.input"), 12, "时间线")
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
        XCTAssertTrue(text(containing: "先在 Mac 的 DSH 里安装网关插件").waitForExistence(timeout: 5),
                      "首次打开应清楚显示先安装网关插件的步骤")
        attach("01-pairing")

        let secs = pairDevice()
        XCTAssertLessThan(secs, 30, "① 配对耗时 \(String(format: "%.1f", secs))s 应小于 30s")
        // wait for sessions / workspace / models to arrive
        sleep(1)
        // A host with existing history opens the latest session straight away; return to Home to start a fresh one.
        if field("composer.input").waitForExistence(timeout: 2) {
            attach("02-latest-session")
            ensureHome()
        }
        attach("02-home")

        // ② one sentence creates a session and streams
        let input = field("home.input")
        input.tap()
        input.typeText(defaultTitle)
        button("home.send").tap()
        waitFor(field("composer.input"), 10, "② 新建会话后进入时间线")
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

        // Host-injected context (e.g. `<system-reminder>` time context that the mock records on
        // every turn) is model-facing only: exactly one user bubble (the instruction above) and
        // none of the reminder payload ever shows up in the session window.
        XCTAssertFalse(text(containing: "system-reminder").exists, "系统注入的 system-reminder 不应显示")
        XCTAssertFalse(text(containing: "Time sampled while preparing").exists, "宿主注入的时间上下文不应显示")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "timeline.userBubble").count, 1, "会话窗口只应显示 1 条用户输入气泡")

        // 0.4.11: intermediate work is one quiet status+timing strip with at most three key
        // steps; thinking / stage replies / tool detail live in the small process sheet.
        XCTAssertTrue(button("timeline.steps").waitForExistence(timeout: 8), "过程应收敛为紧凑状态条")
        XCTAssertFalse(text(containing: "用户希望生成报告文件").exists, "思考过程应默认隐藏")
        XCTAssertFalse(text(containing: "好的，我来整理一份报告").exists, "中间文本应默认隐藏")
        XCTAssertFalse(text(containing: "已允许一次").exists, "工具决策留痕默认折叠")
        let processLabel = button("timeline.steps").label
        XCTAssertTrue(processLabel.contains("已完成") && processLabel.contains("用时"), "状态条应含完成状态与用时：\(processLabel)")
        XCTAssertTrue(processLabel.contains("执行了命令") || processLabel.contains("已写入文件") || processLabel.contains("修改了文件"),
                      "状态条摘要应来自 dsh 活动类别：\(processLabel)")
        // 0.4.18: completed turns collapse to one quiet status line; key-step chips live
        // inside the process sheet instead of adding a second row to the transcript.
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'process.key.'")).count, 0,
                       "完成后的关键步骤默认折叠，不再占用主会话第二行")
        attach("04b-compact-process-strip")
        XCTAssertTrue(expandLastStep() != nil, "点击状态条后应在小窗中打开并展开工具步骤")
        attach("04c-key-steps-expanded")

        // ⑦ decision trace + exit code (revealed inside the expanded tool step)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "tool.decisionTrace").firstMatch.waitForExistence(timeout: 8), "④ 决策留痕")
        XCTAssertTrue(text(containing: "已允许一次").exists, "④ 留痕显示已允许一次")
        XCTAssertTrue(app.staticTexts["exit 0"].waitForExistence(timeout: 6), "⑦ 工具卡显示 exit code")
        XCTAssertTrue(text(containing: "42 ms").exists || text(containing: " ms").exists, "⑦ 工具卡显示耗时")

        // Tapping the thinking step swaps the open detail to the full reasoning text.
        let thinkRows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'step.thinking.'"))
        if thinkRows.count > 0 {
            let trow = thinkRows.element(boundBy: thinkRows.count - 1)
            XCTAssertTrue(scrollToHittable(trow, maxSwipes: 5), "思考步骤应可滚动到并点按")
            trow.tap()
            XCTAssertTrue(text(containing: "用户希望生成报告文件").waitForExistence(timeout: 6), "点击思考步骤后显示思考细节")
            attach("04d-thinking-expanded")
        }
        closeProcessSheet()

        // ⑧ result file chip
        let chip = button("fileChip.report.md")
        waitFor(chip, 8, "⑧ 结果文件 chip")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "files.card").firstMatch.exists, "⑧ 结果文件卡片")
        attach("04b-done-with-chip")

        // ⑩ server-side single decision for this session
        let allowsAfter = activityItems(80).filter { ($0["action"] as? String) == "allow" }.count
        XCTAssertEqual(allowsAfter - allowsBefore, 1, "⑩ 双击允许只应新增一条 allow 留痕，实际新增 \(allowsAfter - allowsBefore) 条")

        // ⑧ open result file content
        XCTAssertTrue(scrollToHittable(chip, maxSwipes: 4), "滚动到结果文件卡片")
        chip.tap()
        XCTAssertTrue(text(containing: "任务报告").waitForExistence(timeout: 10), "⑧ 结果文件内容查看")
        attach("07-file-report")
        // 0.4.26: a file opened from the conversation returns directly to that session;
        // it must not stop on the workspace file browser first.
        XCTAssertTrue(field("file.back").waitForExistence(timeout: 6), "会话内打开的文件应有返回会话键")
        XCTAssertFalse(button("viewer.back").exists, "不应先落到工作区文件页")
        field("file.back").tap()
        waitFor(field("composer.input"), 8, "直接回到时间线")
        XCTAssertFalse(button("viewer.back").exists, "返回后不应出现工作区返回键")
    }

    // MARK: - ⑥ ⑨ ⑦⑧ file/results views

    func test02_resultFilesChangesAndPill() {
        launchAndPair()
        ensureHome()
        if app.staticTexts[defaultTitle].firstMatch.waitForExistence(timeout: 5) {
            openSessionFromHome()
        } else {
            // Standalone run (test01 not before us in the same mock state): create the report
            // turn ourselves so this test does not depend on another test's session.
            let homeInput = field("home.input")
            waitFor(homeInput, 8, "主页输入框")
            homeInput.tap()
            homeInput.typeText(defaultTitle)
            button("home.send").tap()
            waitFor(field("composer.input"), 12, "新建会话进入时间线")
            waitFor(button("approve.allow"), 18, "报告写入审批")
            button("approve.allow").tap()
            XCTAssertTrue(text(containing: "报告已写入").waitForExistence(timeout: 20), "报告轮完成")
            sleep(1)
        }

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
            // 0.4.11 compact process: a short two-turn transcript (no inline thinking/tool
            // cards anymore) may fit the viewport, so there is no scroll offset to show the
            // back-to-bottom pill for. The pill is only expected when content overflows.
            XCTAssertGreaterThanOrEqual(app.buttons.matching(identifier: "timeline.steps").count, 1,
                                        "短会话仍应保留紧凑过程条")
            attach("09-compact-short-transcript-fits")
        }
        sleep(1)

        // ⑦ tool result viewer — expand the folded tool step of this turn first
        XCTAssertNotNil(expandLastStep(), "关键步骤应包含本轮工具调用")
        let open = app.buttons.matching(identifier: "tool.openResult")
        XCTAssertGreaterThan(open.count, 0, "⑦ 工具卡应有查看完整输出入口")
        let openBtn = open.element(boundBy: open.count - 1)
        XCTAssertTrue(scrollToHittable(openBtn, maxSwipes: 4), "滚动到查看完整输出入口")
        openBtn.tap()
        XCTAssertTrue(text(containing: "total 24").waitForExistence(timeout: 10), "⑦ 结果查看器显示行号输出")
        attach("06-result-viewer")
        waitFor(button("viewer.back"), 5, "结果查看器返回")
        button("viewer.back").tap()
        waitFor(field("composer.input"), 8, "回到时间线")

        // FileViewer tabs via session menu
        let menu = button("timeline.sessionSettings")
        waitFor(menu, 6, "会话菜单")
        menu.tap()
        let entry = app.buttons["结果文件（全部产物）"]
        waitFor(entry, 6, "结果文件（全部产物）")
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
        ensureHome()
        sleep(2)
        // fresh session: earlier tests may have switched an old session to auto (allow_session),
        // so create our own via one sentence from Home (triggers an approval under ask mode).
        let homeInput = field("home.input")
        homeInput.tap()
        homeInput.typeText("hello")
        button("home.send").tap()
        waitFor(field("composer.input"), 10, "新建会话后进入时间线")
        // Changing a dsh permission preset never approves an already-pending call, so approve the
        // initial workspace-write call first (the preset only governs future calls).
        waitFor(button("approve.allow"), 18, "初始 hello 审批")
        button("approve.allow").tap()
        XCTAssertTrue(text(containing: "执行完成").waitForExistence(timeout: 20), "初始 hello 完成")
        sleep(1)

        // ⑥ dsh permission presets (not a made-up ask/auto toggle)
        let capsule = button("mode.capsule")
        waitFor(capsule, 6, "权限预设胶囊")
        XCTAssertTrue(capsule.label.contains("工作区内修改"), "初始应为 dsh 的 workspace-write 标签，实际：\(capsule.label)")
        attach("06-permission-workspace-write")
        XCTAssertTrue(selectPermissionPreset("完全权限", confirmRisk: true), "选择 dsh 完全权限")
        XCTAssertTrue(waitCapsuleLabel("完全权限"), "⑥ 胶囊应显示完全权限，实际：\(capsule.label)")
        attach("06-permission-full-access")

        // ⑤ auto run without reminder + ③ interject while running
        sendInTimeline("slow task")
        let input = field("composer.input")
        input.tap()
        input.typeText("more")
        button("composer.send").tap()
        XCTAssertTrue(text(containing: "已插话").waitForExistence(timeout: 6), "③ 运行中发送应提示已插话")
        attach("03-steer-toast")

        XCTAssertTrue(text(containing: "执行完成").waitForExistence(timeout: 20), "⑤ 慢任务完成")
        XCTAssertFalse(button("approve.allow").exists, "⑤ 免确认下不应出现确认卡")
        XCTAssertNotNil(expandLastStep(), "⑤ 关键步骤应包含自动执行的工具")
        XCTAssertTrue(text(containing: "自动通过 · 未提醒").waitForExistence(timeout: 10), "⑤ 宿主 auto 直接运行并显示未提醒标签")
        sleep(1)
        attach("05-auto-no-reminder")
        closeProcessSheet()

        // switch back to dsh's workspace-write preset
        XCTAssertTrue(selectPermissionPreset("工作区内修改"), "切回工作区内修改")
        XCTAssertTrue(waitCapsuleLabel("工作区内修改"), "切回工作区内修改")

        // deny path
        sendInTimeline("fail test")
        waitFor(button("approve.deny"), 18, "拒绝按钮")
        button("approve.deny").tap()
        XCTAssertNotNil(expandLastStep(), "拒绝后工具应折叠进关键步骤")
        XCTAssertTrue(text(containing: "操作被用户拒绝").waitForExistence(timeout: 20), "拒绝后工具结果输出")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "tool.decisionTrace").firstMatch.waitForExistence(timeout: 8), "拒绝决策留痕")
        XCTAssertFalse(button("approve.allow").exists, "拒绝后确认卡应消失")
        sleep(1)
        attach("04c-denied")
        closeProcessSheet()

        // ⑥ desktop turns off "allow phone to toggle auto" → capsule locked (read-only)
        patchPermissions(did, ["allowToggleAuto": false])
        sleep(2)
        XCTAssertTrue(capsule.label.contains("工作区内修改"), "关闭切换权限不应改变当前权限预设")
        capsule.tap()
        XCTAssertTrue(text(containing: "桌面端未允许切换权限").waitForExistence(timeout: 5), "⑥ 锁定后点按仅提示")
        attach("06-mode-locked")

        // restore for later tests
        patchPermissions(did, ["allowToggleAuto": true])
        sleep(1)
    }

    // MARK: - Settings / Jobs / foreground resume

    func test04_settingsJobsAndForeground() {
        launchAndPair()
        ensureHome()

        // Settings: main list (icon + title + value) → secondary pages
        button("home.settings").tap()
        waitFor(button("settings.back"), 10, "设置页")
        XCTAssertTrue(button("settings.row.appearance").waitForExistence(timeout: 8), "设置入口 · 外观")
        XCTAssertTrue(button("settings.row.channels").exists, "设置入口 · 连接通道")
        XCTAssertTrue(button("settings.row.devices").exists, "设置入口 · 已配对设备")
        attach("10-settings-main")

        // Secondary page: connection channels (LAN / Tailscale status + actionable hints)
        button("settings.row.channels").tap()
        waitFor(button("settings.channels.back"), 8, "连接通道二级页")
        XCTAssertTrue(text(containing: "连接通道").waitForExistence(timeout: 8), "连接通道页面标题")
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
        button("settings.channels.back").tap()
        waitFor(button("settings.back"), 8, "返回设置主页")

        // Secondary page: permissions & policy
        button("settings.row.permissions").tap()
        waitFor(button("settings.permissions.back"), 8, "权限与审批二级页")
        XCTAssertTrue(text(containing: "当前会话权限").waitForExistence(timeout: 5), "dsh 权限预设说明")
        XCTAssertTrue(text(containing: "可选权限").exists, "dsh 权限目录选项")
        attach("10b-settings-permissions")
        button("settings.permissions.back").tap()
        waitFor(button("settings.back"), 8, "返回设置主页")

        // Secondary page: paired devices
        button("settings.row.devices").tap()
        waitFor(button("settings.devices.back"), 8, "已配对设备二级页")
        XCTAssertTrue(text(containing: "已配对设备").waitForExistence(timeout: 5), "已配对设备页面标题")
        attach("10b-settings-devices")
        button("settings.devices.back").tap()
        waitFor(button("settings.back"), 8, "返回设置主页")

        // Secondary page: this device — rename
        button("settings.row.device").tap()
        waitFor(button("settings.device.back"), 8, "这台手机二级页")
        let rename = button("settings.renameDevice")
        XCTAssertTrue(scrollToHittable(rename, maxSwipes: 4), "「这台手机」改名按钮")
        rename.tap()
        let nameField = field("settings.nameField")
        waitFor(nameField, 5, "设备名输入框")
        nameField.tap()
        nameField.typeText(" X")
        dismissKeyboardIfNeeded()
        let save = button("settings.saveName")
        if save.exists && save.isHittable {
            save.tap()
        } else if app.buttons["保存"].firstMatch.exists {
            app.buttons["保存"].firstMatch.tap()
        }
        XCTAssertTrue(text(containing: "设备名称已更新").waitForExistence(timeout: 8), "设备改名成功")
        sleep(1)
        attach("10c-settings-renamed")

        // back to main settings, scroll to the danger zone (unpair)
        button("settings.device.back").tap()
        waitFor(button("settings.back"), 8, "返回设置主页")
        let unpair = button("settings.unpair")
        XCTAssertTrue(scrollToHittable(unpair, maxSwipes: 6), "滚动到解除配对入口")
        attach("10d-settings-bottom")
        button("settings.back").tap()
        waitFor(field("home.input"), 8, "返回主页")

        // 09 command palette: typing "/" floats the palette above the composer.
        // Create our own session so this test does not depend on test01's history.
        let homeInput = field("home.input")
        waitFor(homeInput, 8, "主页输入框")
        homeInput.tap()
        homeInput.typeText("hello")
        button("home.send").tap()
        waitFor(field("composer.input"), 10, "新建会话后进入时间线")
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

        // Jobs & terminals now live behind 会话设置 → 运行环境 → 查看全部任务与终端.
        XCTAssertEqual(call("POST", "/admin/mock/session-job", [
            "jobId": "job_ui_04", "title": "UI 测试后台任务", "command": "npm run dev", "status": "running",
        ]).status, 200, "seed a running background job for the environment panel")
        let menu = button("timeline.sessionSettings")
        waitFor(menu, 6, "会话设置入口")
        menu.tap()
        let environmentItem = app.buttons["运行环境"]
        waitFor(environmentItem, 6, "运行环境入口")
        environmentItem.tap()
        XCTAssertTrue(field("panel.environment").waitForExistence(timeout: 10), "运行环境面板")
        let jobsItem = button("panel.jobs.all")
        XCTAssertTrue(scrollToHittable(jobsItem, maxSwipes: 4), "查看全部任务与终端")
        jobsItem.tap()
        waitFor(button("jobs.back"), 10, "任务与终端页")
        XCTAssertTrue(text(containing: "后台任务").waitForExistence(timeout: 8), "任务列表")
        XCTAssertTrue(text(containing: "终端会话").exists, "终端列表")
        attach("12-jobs")
        button("jobs.back").tap()
        waitFor(field("composer.input"), 8, "回到时间线")
        ensureHome()

        // background → foreground resync
        XCUIDevice.shared.press(.home)
        sleep(4)
        app.activate()
        waitFor(field("home.input"), 12, "回前台后恢复主页")
        sleep(1)
        attach("13-foreground")
    }

    // MARK: - 文件预览：代码高亮 / 媒体播放 / 大图与上限（0.4.2–0.4.3）

    /// From the timeline: session settings → 结果文件（全部产物） → 文件 tab.
    func openViewerFilesTab() {
        ensureHome()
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
            waitFor(field("composer.input"), 12, "新建会话后进入时间线")
            waitFor(field("composer.input"), 8, "时间线输入框")
        }
        let menu = button("timeline.sessionSettings")
        waitFor(menu, 6, "会话菜单")
        menu.tap()
        let entry = app.buttons["结果文件（全部产物）"]
        waitFor(entry, 6, "结果文件（全部产物）")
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
        // 0.4.26: images inside the file browser can be tapped for the Photos-style full-screen
        // preview too; closing it returns to this file detail page (browser-origin path).
        field("file.image").tap()
        XCTAssertTrue(field("photo.image").waitForExistence(timeout: 10), "文件查看器内图片可进入全屏预览")
        attach("18c-large-image-fullscreen")
        field("photo.close").tap()
        waitFor(field("file.image"), 8, "关闭全屏回到图片文件页")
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

    // MARK: - 0.4.4 interaction redesign: bottom banner / groups drawer / schedules / theme

    func test08_bottomBannerGroupsSchedulesAndTheme() {
        launchAndPair()
        ensureHome()

        // Bottom banner: 会话任务 / 定时任务 / 设置, chat selected by default
        let tabChat = button("tab.chat")
        let tabSched = button("tab.schedules")
        let tabSet = button("tab.settings")
        XCTAssertTrue(tabChat.waitForExistence(timeout: 8), "底部 banner · 会话任务")
        XCTAssertTrue(tabSched.exists && tabSet.exists, "底部 banner 三项齐全")
        XCTAssertTrue(tabChat.label.contains("会话任务") && tabSched.label.contains("定时任务") && tabSet.label.contains("设置"), "banner 文案：\(tabChat.label) / \(tabSched.label) / \(tabSet.label)")
        XCTAssertTrue(tabChat.isSelected, "默认选中会话任务")
        attach("21-bottom-banner")

        // Groups drawer: create a uniquely named session, go back Home, open the drawer,
        // verify the dsh workspace group and jump back into the session from it.
        let hi = field("home.input")
        hi.tap()
        hi.typeText("分组入口")
        button("home.send").tap()
        waitFor(field("composer.input"), 10, "新建会话后进入时间线")
        waitFor(field("composer.input"), 8, "时间线输入框")
        ensureHome()

        button("home.groups").tap()
        XCTAssertTrue(text(containing: "分组与会话").waitForExistence(timeout: 10), "左上角打开分组抽屉")
        XCTAssertTrue(field("group.ws:ws_mock").waitForExistence(timeout: 10), "抽屉应显示 dsh 工作区分组")
        XCTAssertTrue(text(containing: "个分组").exists, "抽屉显示分组/会话数量")
        attach("21b-groups-drawer")
        let groupRow = button("group.ws:ws_mock")
        XCTAssertTrue(waitValue(groupRow, "collapsed"), "分组默认折叠，实际：\((groupRow.value as? String) ?? "nil")")
        XCTAssertFalse(button("group.session.分组入口").exists, "折叠状态下不展示分组下的会话")
        groupRow.tap()
        XCTAssertTrue(waitValue(groupRow, "expanded"), "点按分组展开，实际：\((groupRow.value as? String) ?? "nil")")
        attach("21b-groups-expanded")
        let srow = button("group.session.分组入口")
        waitFor(srow, 8, "分组会话行")
        var k = 0
        while !srow.isHittable && k < 4 { app.swipeUp(); usleep(250_000); k += 1 }
        srow.tap()
        waitFor(field("composer.input"), 10, "点击分组下的会话进入时间线")
        XCTAssertTrue(text(containing: "分组入口").waitForExistence(timeout: 8), "进入的会话显示历史用户输入")
        waitFor(button("approve.allow"), 18, "该会话待确认卡")
        button("approve.allow").tap()
        XCTAssertTrue(text(containing: "执行完成").waitForExistence(timeout: 20), "从分组进入的会话可继续交互")

        // Schedules tab
        tabSched.tap()
        XCTAssertTrue(text(containing: "自动触发 · 立即运行").waitForExistence(timeout: 10), "进入定时任务页")
        XCTAssertTrue(tabSched.isSelected, "定时任务 tab 选中")
        XCTAssertTrue(field("schedule.row.sch_daily_digest").waitForExistence(timeout: 10), "启用中的定时任务")
        XCTAssertTrue(text(containing: "启用中").exists && text(containing: "已暂停").exists && text(containing: "已结束").exists, "三段状态分组齐全")
        attach("22-schedules")

        let runBtn = button("schedule.run.sch_daily_digest")
        XCTAssertTrue(scrollToHittable(runBtn, maxSwipes: 8), "滚动到立即运行按钮")
        runBtn.tap()
        XCTAssertTrue(text(containing: "已立即运行 · 每日进度摘要").waitForExistence(timeout: 12), "立即运行 toast")
        attach("22b-schedule-run-toast")

        let toggle = button("schedule.toggle.sch_health_check")
        XCTAssertTrue(scrollToHittable(toggle, maxSwipes: 12), "滚动到健康检查任务")
        toggle.tap()
        XCTAssertTrue(text(containing: "已恢复定时任务").waitForExistence(timeout: 12), "恢复定时任务")
        sleep(1)
        let toggle2 = button("schedule.toggle.sch_health_check")
        XCTAssertTrue(scrollToHittable(toggle2, maxSwipes: 12), "再次找到健康检查任务")
        toggle2.tap()
        XCTAssertTrue(text(containing: "已暂停定时任务").waitForExistence(timeout: 12), "暂停定时任务")
        sleep(1)

        let del = button("schedule.delete.sch_weekly_review")
        XCTAssertTrue(scrollToHittable(del, maxSwipes: 16), "滚动到已结束任务")
        del.tap()
        let confirmDel = app.buttons["删除「每周代码审查」"].firstMatch
        XCTAssertTrue(confirmDel.waitForExistence(timeout: 8), "删除确认弹窗")
        attach("22c-schedule-delete-confirm")
        confirmDel.tap()
        XCTAssertTrue(text(containing: "已删除定时任务").waitForExistence(timeout: 12), "删除成功 toast")
        sleep(1)
        XCTAssertFalse(field("schedule.row.sch_weekly_review").exists, "删除后任务行移除")
        attach("22d-schedules-after")

        // Settings tab + theme switch (appearance is now a secondary page)
        tabSet.tap()
        waitFor(button("settings.back"), 10, "设置 tab 进入设置页")
        XCTAssertTrue(tabSet.isSelected, "设置 tab 选中")
        button("settings.row.appearance").tap()
        waitFor(button("settings.appearance.back"), 8, "外观二级页")
        let light = button("settings.theme.light")
        XCTAssertTrue(light.waitForExistence(timeout: 8), "主题选项 · 浅色")
        XCTAssertTrue(button("settings.theme.dark").exists, "主题选项 · 深色")
        XCTAssertTrue(waitValue(light, "已选择"), "新安装默认浅色主题")
        attach("23-theme-light-default-settings")
        button("settings.theme.dark").tap()
        XCTAssertTrue(waitValue(button("settings.theme.dark"), "已选择"), "切到深色主题")
        sleep(1)
        attach("23b-theme-dark-settings")

        // Cold relaunch: opens the most recent session automatically and keeps the dark theme.
        app.terminate()
        launch(reset: false)
        XCTAssertTrue(field("composer.input").waitForExistence(timeout: 25), "冷启动应直接进入最近一次会话")
        attach("23c-dark-latest-session")
        ensureHome()
        XCTAssertTrue(tabChat.isSelected, "冷启动后仍在会话任务 tab")
        attach("23d-dark-home")
        button("home.settings").tap()
        waitFor(button("settings.back"), 10, "重启后设置页")
        button("settings.row.appearance").tap()
        waitFor(button("settings.appearance.back"), 8, "重启后外观二级页")
        XCTAssertTrue(waitValue(button("settings.theme.dark"), "已选择"), "重启后主题保持深色")
        button("settings.theme.light").tap()
        XCTAssertTrue(waitValue(button("settings.theme.light"), "已选择"), "恢复浅色主题")
        sleep(1)
        attach("23e-theme-light-restored")
        button("settings.appearance.back").tap()
        waitFor(button("settings.back"), 8, "返回设置主页")
        button("settings.back").tap()
        ensureHome()
    }

    // MARK: - 0.4.4 model picker from the dsh model catalog

    func test08b_modelSwitcher() {
        launchAndPair()
        ensureHome()
        let input = field("home.input")
        input.tap()
        input.typeText("模型测试")
        button("home.send").tap()
        waitFor(field("composer.input"), 10, "新建会话后进入时间线")
        waitFor(button("approve.allow"), 18, "首轮确认卡")
        button("approve.allow").tap()
        XCTAssertTrue(text(containing: "执行完成").waitForExistence(timeout: 20), "首轮完成")

        let chip = button("composer.modelMenu")
        XCTAssertTrue(chip.waitForExistence(timeout: 8), "输入区模型下拉入口")
        XCTAssertTrue(waitValue(chip, "DeepSeek Chat"), "默认模型应显示 DeepSeek Chat，实际：\((chip.value as? String) ?? "nil")")

        chip.tap()
        let gpt = app.buttons["GPT-5"].firstMatch
        XCTAssertTrue(gpt.waitForExistence(timeout: 8), "dsh 模型清单应列出 GPT-5")
        XCTAssertTrue(app.buttons["DeepSeek Reasoner"].firstMatch.exists, "模型清单应列出 DeepSeek Reasoner")
        attach("24-model-menu")
        gpt.tap()
        // The switch toast is transient and can be swallowed by the menu dismissal animation,
        // so rely on the persistent model chip value as the source of truth.
        XCTAssertTrue(waitValue(button("composer.modelMenu"), "GPT-5", 12), "模型标签更新为 GPT-5，实际：\((button("composer.modelMenu").value as? String) ?? "nil")")
        sleep(1)
        attach("24b-model-gpt5")

        button("composer.modelMenu").tap()
        let reasoner = app.buttons["DeepSeek Reasoner"].firstMatch
        XCTAssertTrue(reasoner.waitForExistence(timeout: 8), "再次展开模型清单")
        reasoner.tap()
        XCTAssertTrue(waitValue(button("composer.modelMenu"), "DeepSeek Reasoner", 12), "模型标签更新为 DeepSeek Reasoner，实际：\((button("composer.modelMenu").value as? String) ?? "nil")")

        // The host records `model-selection` notices as user/message context; they must stay hidden.
        XCTAssertFalse(text(containing: "model changed").exists, "模型切换提示属于系统上下文，不应显示")
        XCTAssertFalse(text(containing: "system-reminder").exists, "系统注入的 system-reminder 不应显示")

        // Re-enter the session: the chosen model persists on the host side.
        ensureHome()
        openSessionFromHome("模型测试")
        XCTAssertTrue(waitValue(button("composer.modelMenu"), "DeepSeek Reasoner"), "重新进入会话后仍为所选模型")

        // The next turn runs under the newly selected model.
        sendInTimeline("hello")
        waitFor(button("approve.allow"), 18, "切换模型后下一轮确认卡")
        button("approve.allow").tap()
        XCTAssertTrue(text(containing: "执行完成").waitForExistence(timeout: 20), "切换模型后下一轮对话可用")
        XCTAssertTrue(waitValue(button("composer.modelMenu"), "DeepSeek Reasoner"), "完成一轮后模型保持 DeepSeek Reasoner")
    }

    // MARK: - ⑭ revocation (destructive: wipes devices)

    func test09_revokedDeviceSignedOut() {
        launchAndPair()
        let r = call("POST", "/admin/devices/revoke-all", [:])
        XCTAssertEqual(r.status, 200, "revoke-all: \(r.text)")
        waitFor(field("pair.host"), 10, "⑭ 吊销后回到配对页")
        XCTAssertTrue(text(containing: "吊销").waitForExistence(timeout: 5) || text(containing: "重新配对").exists, "⑭ 吊销提示")
        let saved = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pair.saved.")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5), "⑭ 吊销后仍保留已保存的配对记录")
        attach("14-revoked")
    }

    // MARK: - saved Mac reconnects after a temporary host outage (opt-in orchestration)

    /// Run with DSH_UITEST_RECOVERY=1 and an external watcher that restarts the mock host on
    /// 127.0.0.1:30801 (same state dir) after `/admin/mock/shutdown`. Proves the exact
    /// network-recovery flow: saved pairing survives the offline screen and one tap reconnects
    /// without any new pairing code.
    func test12_savedMacReconnectsAfterNetworkRecovery() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DSH_UITEST_RECOVERY"] == "1",
                          "requires mock host restart watcher")
        launchAndPair()
        XCTAssertTrue(waitForAny([field("composer.input"), field("home.input")], 20), "配对后进入主界面")

        call("POST", "/admin/mock/shutdown", [:])
        sleep(1)
        app.terminate()
        launch(reset: false)
        XCTAssertTrue(app.staticTexts["无法连接主机"].waitForExistence(timeout: 25), "主机不可达应显示离线态")

        let changeHost = button("offline.changeHost")
        XCTAssertTrue(scrollToHittable(changeHost, maxSwipes: 6), "离线页应提供更换电脑入口")
        changeHost.tap()
        waitFor(field("pair.host"), 10, "配对页")
        let saved = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pair.saved.")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5), "配对页应显示已保存的电脑")
        attach("16-saved-mac-on-pairing")

        // Wait for the external watcher to bring the mock host back, then reconnect using the
        // saved record. No QR scan / host address / 6-digit code is entered from here on.
        var hostBack = false
        let deadline = Date().addingTimeInterval(45)
        while Date() < deadline {
            if call("GET", "/health").status == 200 { hostBack = true; break }
            usleep(500_000)
        }
        XCTAssertTrue(hostBack, "mock host should be restarted by the test watcher")

        _ = scrollToHittable(saved, maxSwipes: 4)
        saved.tap()
        XCTAssertTrue(waitForAny([field("composer.input"), field("home.input")], 25), "点击已保存电脑后应无需配对直接连上")
        sleep(1)
        attach("16-reconnected-via-saved-mac")
    }

    // MARK: - ⑬ background >5 min → foreground resync

    func test10_longBackgroundResume() {
        launchAndPair()
        guard let did = latestDeviceId() else { XCTFail("无设备"); return }
        patchPermissions(did, ["allowToggleAuto": true, "followHost": true, "readOnly": false])
        XCUIDevice.shared.press(.home)
        sleep(1)
        app.activate()
        ensureHome()
        sleep(2)

        let input = field("home.input")
        input.tap()
        input.typeText("hello")
        button("home.send").tap()
        waitFor(field("composer.input"), 10, "新建会话后进入时间线")
        // Switching a dsh permission preset never approves an already-pending call; clear the
        // initial workspace-write approval before moving to full access.
        waitFor(button("approve.allow"), 18, "初始 hello 审批")
        button("approve.allow").tap()
        XCTAssertTrue(text(containing: "执行完成").waitForExistence(timeout: 20), "初始 hello 完成")
        sleep(1)
        let capsule = button("mode.capsule")
        waitFor(capsule, 6, "权限预设胶囊")
        XCTAssertTrue(selectPermissionPreset("完全权限", confirmRisk: true), "先切到 dsh 完全权限，后台期间完成回复")
        XCTAssertTrue(waitCapsuleLabel("完全权限"), "完全权限切换成功")

        sendInTimeline("slow task")
        // Background immediately: the slow turn completes on the host while iOS suspends the app.
        XCUIDevice.shared.press(.home)
        sleep(305)
        app.activate()
        waitFor(field("composer.input"), 15, "回前台仍停留时间线")
        XCTAssertTrue(text(containing: "执行完成").waitForExistence(timeout: 20), "⑬ 回前台后补齐后台期间完成的回复")
        XCTAssertNotNil(expandLastStep(), "⑬ 展开关键步骤中的工具")
        XCTAssertTrue(text(containing: "自动通过 · 未提醒").waitForExistence(timeout: 8), "免确认工具卡保留自动通过标签")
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
        ensureHome()
        sleep(2)

        let input = field("home.input")
        input.tap()
        input.typeText("hello")
        button("home.send").tap()
        waitFor(field("composer.input"), 10, "新建会话后进入时间线")
        let capsule = button("mode.capsule")
        waitFor(capsule, 6, "权限预设胶囊")
        XCTAssertTrue(capsule.label.contains("工作区内修改"), "初始权限预设，实际：\(capsule.label)")

        // Inject a host-side permission-preset failure → label must stay on the last confirmed dsh value.
        let injected = call("POST", "/admin/mock/fail-next-mode", [:])
        XCTAssertEqual(injected.status, 200, "fail-next-mode: \(injected.text)")
        capsule.tap()
        let readOnly = app.buttons["仅可查看"].firstMatch
        XCTAssertTrue(readOnly.waitForExistence(timeout: 5), "dsh 的仅可查看选项")
        readOnly.tap()
        XCTAssertTrue(text(containing: "切换权限失败").waitForExistence(timeout: 10), "⑪ 切换权限失败应有提示")
        XCTAssertTrue(capsule.label.contains("工作区内修改"), "⑪ 失败后仍显示上一个已确认的权限，实际：\(capsule.label)")
        sleep(1)
        attach("11-permission-switch-failed")

        // Retry succeeds: busy flag released, no stuck spinner (full access uses dsh's risk gate).
        XCTAssertTrue(selectPermissionPreset("完全权限", confirmRisk: true), "⑪ 失败后重试完全权限")
        XCTAssertTrue(waitCapsuleLabel("完全权限"), "⑪ 重试后胶囊显示完全权限，实际：\(capsule.label)")
        sleep(1)
        attach("11-permission-retry-ok")

        // Drop the host entirely, then relaunch with stored credentials → explicit offline screen.
        call("POST", "/admin/mock/shutdown", [:])
        sleep(1)
        app.terminate()
        launch(reset: false)
        XCTAssertTrue(app.staticTexts["无法连接主机"].waitForExistence(timeout: 25), "⑮ 主机不可达应显示明确错误态")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '重试连接'")).firstMatch.exists, "⑮ 离线态提供重试按钮")
        XCTAssertTrue(text(containing: "Tailscale").exists, "⑮ 离线态给出排查清单")
        attach("15-offline-host-down")

        // Leaving the offline screen for the pairing page must not wipe the saved Mac.
        XCTAssertTrue(text(containing: "配对信息已保存在本机").waitForExistence(timeout: 5), "⑮ 离线态提示配对信息已保存")
        let changeHost = button("offline.changeHost")
        XCTAssertTrue(scrollToHittable(changeHost, maxSwipes: 6), "⑮ 滚动到更换电脑入口")
        changeHost.tap()
        waitFor(field("pair.host"), 10, "⑮ 回到配对页")
        let saved = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pair.saved.")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5), "⑮ 从离线页返回配对页后已保存记录仍在")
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

    func waitGone(_ el: XCUIElement, _ timeout: TimeInterval = 8) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !el.exists { return true }
            usleep(150_000)
        }
        return !el.exists
    }

    // MARK: - 0.4.8 workspace drawer mirrors dsh's workspace browser

    func test13_workspaceDrawerMatchesDshUngroupedAndLiveMembership() {
        launchAndPair()
        ensureHome()

        // 1) A normal workspace member, created through the app (default workspace = ws_mock).
        let composer = field("home.input")
        composer.tap()
        composer.typeText("分组内成员")
        button("home.send").tap()
        XCTAssertTrue(field("composer.input").waitForExistence(timeout: 10), "新建成员会话")
        ensureHome()

        // 2) Two independent sessions with DIFFERENT cwds, created like dsh's cwd-only sessions:
        //    they are in no workspace sessionIds ledger.
        let a = call("POST", "/admin/mock/standalone-session", ["cwd": "/tmp/dsh-mock-indep-alpha", "title": "独立会话甲", "text": "甲"])
        XCTAssertEqual(a.status, 200, "mock standalone A: \(a.text)")
        let b = call("POST", "/admin/mock/standalone-session", ["cwd": "/tmp/dsh-mock-indep-beta", "title": "独立会话乙", "text": "乙"])
        XCTAssertEqual(b.status, 200, "mock standalone B: \(b.text)")
        let aid = ((a.json?["session"] as? [String: Any])?["sessionId"] as? String) ?? ""
        XCTAssertFalse(aid.isEmpty, "独立会话 A 的 id")

        button("home.groups").tap()
        XCTAssertTrue(text(containing: "分组与会话").waitForExistence(timeout: 10), "打开分组抽屉")
        XCTAssertTrue(button("group.ws:ws_mock").waitForExistence(timeout: 10), "工作区分组")
        let ungrouped = button("group.ungrouped")
        XCTAssertTrue(ungrouped.waitForExistence(timeout: 10), "独立会话应归入唯一的「未分组」")
        XCTAssertEqual(ungrouped.label, "未分组")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "group.cwd:")).count, 0,
                       "不得再按 cwd 拆出分组（独立会话不应当作工作区列出）")

        button("group.ws:ws_mock").tap()
        XCTAssertTrue(waitValue(button("group.ws:ws_mock"), "expanded"), "展开工作区")
        ungrouped.tap()
        XCTAssertTrue(waitValue(ungrouped, "expanded"), "展开未分组")
        XCTAssertTrue(button("group.session.分组内成员").waitForExistence(timeout: 8), "工作区成员在其工作区分组内")
        XCTAssertTrue(button("group.session.独立会话甲").waitForExistence(timeout: 8), "独立会话甲在未分组内")
        XCTAssertTrue(button("group.session.独立会话乙").waitForExistence(timeout: 8), "独立会话乙在未分组内")
        attach("24a-dsh-ungrouped-bucket")

        // Collapse the workspace so the ungrouped rows are the only ones on screen; the
        // upcoming WS-driven regroup is then observable by 甲 disappearing.
        button("group.ws:ws_mock").tap()
        XCTAssertTrue(waitValue(button("group.ws:ws_mock"), "collapsed"), "折叠工作区")
        XCTAssertTrue(button("group.session.独立会话甲").exists && button("group.session.独立会话乙").exists,
                      "折叠工作区不影响未分组中的独立会话")

        // 3) dsh attaches 甲 to ws_mock: gateway pushes the workspace ledger over WS and the
        //    open drawer regroups immediately (no pull-to-refresh, no reopen).
        let attachRes = call("POST", "/admin/mock/workspace-attach", ["workspaceId": "ws_mock", "sessionId": aid])
        XCTAssertEqual(attachRes.status, 200, "mock attach: \(attachRes.text)")
        XCTAssertTrue(waitGone(button("group.session.独立会话甲")), "WS frame 到达后甲移出未分组（工作区折叠中）")
        XCTAssertTrue(button("group.session.独立会话乙").exists, "未分组的乙仍保留")
        attach("24b-live-membership-moved-out")

        button("group.ws:ws_mock").tap()
        XCTAssertTrue(waitValue(button("group.ws:ws_mock"), "expanded"), "再展开工作区")
        XCTAssertTrue(button("group.session.独立会话甲").waitForExistence(timeout: 8), "甲已出现在工作区分组内")
        ungrouped.tap()
        XCTAssertTrue(waitValue(ungrouped, "collapsed"), "折叠未分组以验证甲不在其中")
        XCTAssertTrue(waitGone(button("group.session.独立会话乙")), "乙随折叠的未分组隐藏")
        XCTAssertTrue(button("group.session.独立会话甲").exists, "甲属于已展开的工作区，仍在屏幕上")
        attach("24c-live-membership-in-workspace")
    }

    // MARK: - 0.4.8 optional real-host check (skipped unless DSH_UITEST_LIVE=1)

    /// Runs against the real desktop host (not the mock): requires the loopback gateway on
    /// 127.0.0.1:30800, DSH_UITEST_LIVE=1 and DSH_UITEST_TOKEN for the read-only expectations.
    /// It pairs a fresh simulator device and asserts the drawer equals the host's own ledger:
    /// one group per workspace + exactly one 未分组 bucket, with dsh's visible session count.
    func test14_liveHostWorkspaceDrawerMatchesDsh() throws {
        guard ProcessInfo.processInfo.environment["DSH_UITEST_LIVE"] == "1" else {
            throw XCTSkip("set DSH_UITEST_LIVE=1 and DSH_UITEST_TOKEN to run against the real dsh host")
        }
        let token = ProcessInfo.processInfo.environment["DSH_UITEST_TOKEN"] ?? ""
        XCTAssertFalse(token.isEmpty, "需要只读探测设备的 token")

        func liveGet(_ path: String) -> [String: Any]? {
            var req = URLRequest(url: URL(string: base + path)!)
            req.timeoutInterval = 8
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            var out: [String: Any]?
            let sem = DispatchSemaphore(value: 0)
            URLSession.shared.dataTask(with: req) { data, _, _ in
                if let data, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { out = obj }
                sem.signal()
            }.resume()
            _ = sem.wait(timeout: .now() + 10)
            return out
        }

        let workspaces = (liveGet("/workspaces")?["workspaces"] as? [[String: Any]]) ?? []
        let sessions = (liveGet("/sessions?archived=false")?["sessions"] as? [[String: Any]]) ?? []
        XCTAssertGreaterThan(workspaces.count, 0, "real host should have workspaces")
        let accounted = Set(workspaces.flatMap { ($0["sessionIds"] as? [String]) ?? [] })
        let visible = sessions.filter { ($0["blank"] as? Bool) != true && ($0["archived"] as? Bool) != true }
        let stray = visible.filter { !accounted.contains(($0["sessionId"] as? String) ?? "") }
        XCTAssertGreaterThan(stray.count, 0, "real host should have independent sessions")
        let expectedGroups = workspaces.count + 1
        let expectedSummary = "\(expectedGroups) 个分组 · \(visible.count) 个会话"

        launch(reset: true)
        waitFor(field("pair.host"), 15, "配对页")
        let begin = call("POST", "/admin/pair/begin", [:])
        let code = begin.json?["code"] as? String ?? ""
        XCTAssertEqual(code.count, 6, "真实宿主配对码：\(begin.text)")
        let host = begin.json?["loopbackOrigin"] as? String ?? "http://127.0.0.1:30800"
        let hostField = field("pair.host")
        _ = scrollToHittable(hostField, maxSwipes: 6)
        hostField.tap()
        hostField.typeText(host)
        dismissKeyboardIfNeeded()
        let codeField = field("pair.code")
        _ = scrollToHittable(codeField, maxSwipes: 5)
        codeField.tap()
        codeField.typeText(code)
        dismissKeyboardIfNeeded()
        let submit = button("pair.submit")
        if !submit.isHittable { app.swipeUp() }
        submit.tap()
        XCTAssertTrue(waitForAny([field("composer.input"), field("home.input")], 25), "配对后进入主界面")
        // The post-pair refresh briefly shows Home before auto-opening the newest session;
        // let that transition settle so ensureHome sees the final screen.
        sleep(2)
        ensureHome()

        button("home.groups").tap()
        XCTAssertTrue(text(containing: "分组与会话").waitForExistence(timeout: 15), "打开分组抽屉")
        XCTAssertTrue(button("group.ungrouped").waitForExistence(timeout: 20), "真实宿主存在唯一的未分组")
        XCTAssertTrue(text(containing: expectedSummary).waitForExistence(timeout: 20),
                      "分组/会话汇总应与 dsh 账本一致：期望 \(expectedSummary)")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "group.cwd:")).count, 0,
                       "0.4.8 起不再按 cwd 拆组")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "group.ws:")).count, workspaces.count,
                       "每个 dsh 工作区一组")
        XCTAssertEqual(button("group.ungrouped").label, "未分组")

        // Expand the first host workspace: its ledger members (and only members) show there.
        let firstWs = workspaces[0]
        let firstWsId = firstWs["workspaceId"] as? String ?? ""
        let firstWsTitle = firstWs["title"] as? String ?? ""
        let firstMember = visible.first { s in
            let sid = s["sessionId"] as? String ?? ""
            return ((firstWs["sessionIds"] as? [String]) ?? []).contains(sid)
        }
        let firstMemberTitle = firstMember?["title"] as? String ?? ""
        let firstHeader = button("group.ws:\(firstWsId)")
        XCTAssertTrue(firstHeader.exists, "工作区 \(firstWsTitle) 应显示")
        firstHeader.tap()
        XCTAssertTrue(waitValue(firstHeader, "expanded"), "展开第一个工作区")
        if !firstMemberTitle.isEmpty {
            XCTAssertTrue(button("group.session.\(firstMemberTitle)").waitForExistence(timeout: 8),
                          "账本成员 \(firstMemberTitle) 应在其工作区分组内")
        }

        // Expand 未分组: independent sessions (many distinct cwds) all live in this one bucket.
        let ungrouped = button("group.ungrouped")
        ungrouped.tap()
        XCTAssertTrue(waitValue(ungrouped, "expanded"), "展开未分组")
        var checked = 0
        for s in stray.prefix(4) {
            let title = s["title"] as? String ?? ""
            if title.isEmpty { continue }
            XCTAssertTrue(button("group.session.\(title)").waitForExistence(timeout: 8),
                          "未分组应列出独立会话 \(title)（cwd=\(s["cwd"] ?? "")）")
            checked += 1
        }
        XCTAssertGreaterThan(checked, 1, "应验证多个 cwd 不同的独立会话同属未分组")
        attach("25-live-dsh-workspace-drawer")
    }

    func test05_appearanceSettings() {
        launchAndPair()
        ensureHome()

        button("home.settings").tap()
        waitFor(button("settings.back"), 10, "设置页")
        XCTAssertTrue(button("settings.row.appearance").waitForExistence(timeout: 8), "设置入口 · 外观")
        button("settings.row.appearance").tap()
        waitFor(button("settings.appearance.back"), 8, "外观二级页")
        XCTAssertTrue(text(containing: "显示与语言").waitForExistence(timeout: 8), "显示与语言页面标题")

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
        XCTAssertTrue(button("settings.appearance.back").exists, "English 下返回按钮仍可用")
        sleep(1)
        attach("12-language-english")

        // Whole app follows the language: Home flips to English too
        button("settings.appearance.back").tap()
        waitFor(button("settings.back"), 8, "返回设置主页（英文）")
        XCTAssertTrue(text(containing: "Settings").waitForExistence(timeout: 8), "English 下设置主页标题变英文")
        button("settings.back").tap()
        waitFor(field("home.input"), 8, "返回主页")
        XCTAssertTrue(text(containing: "Sessions").waitForExistence(timeout: 8), "English 下主页标题变英文")
        sleep(1)
        attach("12-language-english-home")
        button("home.settings").tap()
        waitFor(button("settings.back"), 10, "回到设置页")
        button("settings.row.appearance").tap()
        waitFor(button("settings.appearance.back"), 8, "重新进入外观二级页")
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
        let relaunched = waitForAny([field("composer.input"), field("home.input")], 25)
        XCTAssertTrue(relaunched, "重启后进入主界面")
        ensureHome()
        waitFor(text(containing: "Sessions"), 10, "重启后进入英文主页")
        button("home.settings").tap()
        waitFor(button("settings.back"), 10, "重启后设置页")
        button("settings.row.appearance").tap()
        waitFor(button("settings.appearance.back"), 8, "重启后外观二级页")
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
        button("settings.appearance.back").tap()
        waitFor(button("settings.back"), 8, "返回设置主页")
        button("settings.back").tap()
        waitFor(field("home.input"), 8, "返回主页")
    }

    // MARK: - 0.4.9 · dsh key-step groups / turn changes / session panel

    func test15_keyStepsTurnChangesAndSessionPanel() {
        launchAndPair()
        ensureHome()

        let input = field("home.input")
        input.tap()
        input.typeText("写一份报告")
        button("home.send").tap()
        waitFor(field("composer.input"), 10, "进入新会话")
        waitFor(button("approve.allow"), 18, "写文件审批")
        button("approve.allow").tap()
        XCTAssertTrue(text(containing: "报告已写入").waitForExistence(timeout: 20), "本轮完成")

        // 0.4.11 compact process: one quiet strip per turn (status + elapsed + up to three key
        // step categories). Stage replies, thinking and tools never live in the main transcript.
        XCTAssertFalse(text(containing: "第 1 轮完成").exists, "正常完成轮不再显示多余的轮完成分隔线")
        let headers = app.buttons.matching(identifier: "timeline.steps")
        let hDeadline = Date().addingTimeInterval(12)
        while headers.count < 1 && Date() < hDeadline { usleep(200_000) }
        XCTAssertEqual(headers.count, 1, "一轮只保留一个紧凑过程条，不再按阶段回复拆成多组")
        for i in 0..<headers.count {
            XCTAssertEqual(headers.element(boundBy: i).value as? String, "collapsed",
                           "过程条 \(i) 默认收起，不铺开步骤")
        }
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'step.'")).count, 0,
                       "主会话不应暴露步骤行")
        XCTAssertFalse(text(containing: "用户希望生成报告文件").exists, "思考过程应默认隐藏")
        XCTAssertFalse(text(containing: "好的，我来整理一份报告").exists, "阶段回复不进入主会话")
        let header = headers.firstMatch
        XCTAssertTrue(header.label.contains("已完成") && header.label.contains("用时"),
                      "过程条应显示完成状态与执行时间：\(header.label)")
        XCTAssertTrue(header.label.contains("已写入文件") || header.label.contains("执行了命令"),
                      "关键步骤摘要应使用 dsh 活动文案：\(header.label)")
        let keyCount = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'process.key.'")).count
        XCTAssertEqual(keyCount, 0, "完成后只保留一行安静状态，关键步骤收进过程小窗")
        attach("27a-compact-process-strip")

        // Whole strip: the sheet holds the key-step summary and every detail (thinking,
        // stage reply, tools); the main chat never shows any of it expanded.
        XCTAssertTrue(header.isHittable, "过程条仍在时间线可点位置")
        header.tap()
        XCTAssertTrue(button("process.sheet.close").waitForExistence(timeout: 5), "点状态/用时行打开本轮过程")
        XCTAssertTrue(text(containing: "本轮过程").waitForExistence(timeout: 5), "小窗标题")
        XCTAssertTrue(text(containing: "关键步骤").waitForExistence(timeout: 5), "小窗内展示关键步骤摘要")
        attach("27b-key-steps-sheet")
        let allToolRows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'step.tool.'"))
        XCTAssertGreaterThan(allToolRows.count, 0, "本轮过程包含工具步骤")
        let allThinkingRows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'step.thinking.'"))
        XCTAssertGreaterThan(allThinkingRows.count, 0, "思考保留在按需打开的过程小窗中")
        let stageRows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'step.note.'"))
        XCTAssertGreaterThan(stageRows.count, 0, "阶段回复收纳在小窗明细中")
        attach("27b2-turn-process-sheet")
        closeProcessSheet()

        // 0.4.9 turn changes: dsh presents the files changed by this turn + line counts at the end.
        let cards = app.buttons.matching(NSPredicate(format:
            "identifier BEGINSWITH %@ AND NOT identifier CONTAINS %@ AND NOT identifier CONTAINS %@",
            "turn.changes.", ".file.", ".toggle"))
        let card = cards.firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20), "轮末应出现本轮改动卡片")
        XCTAssertTrue(card.label.contains("本轮改动"), "改动卡片标题：\(card.label)")
        XCTAssertTrue(card.label.contains("已编辑 1 个文件"), "改动卡片默认只显示文件数量：\(card.label)")
        XCTAssertFalse(card.label.contains("report.md"), "默认收起时不显示已编辑文件名：\(card.label)")
        XCTAssertFalse(button("turn.changes.file.0").exists, "默认收起时不展示文件行")
        XCTAssertTrue(scrollToHittable(card, maxSwipes: 10), "滚动到改动卡片")
        attach("27c-turn-changes-collapsed")
        card.tap()
        XCTAssertTrue(button("turn.changes.file.0").waitForExistence(timeout: 6), "点开后才显示已编辑文件行")
        attach("27c2-turn-changes-expanded")
        button("turn.changes.file.0").tap()
        XCTAssertTrue(text(containing: "第 1 轮 · 1 个文件").waitForExistence(timeout: 10), "打开本轮改动对比")
        let fileChip = button("changes.file.0")
        XCTAssertTrue(fileChip.waitForExistence(timeout: 6), "改动的文件选择 chip")
        XCTAssertTrue(waitValue(fileChip, "selected"), "默认选中改动的文件")
        XCTAssertTrue(text(containing: "任务报告").waitForExistence(timeout: 15), "本轮 diff 文本")
        attach("27d-turn-changes-diff")
        button("changes.close").tap()
        waitFor(field("composer.input"), 8, "关闭本轮改动")

        // 0.4.9 session panel: environment + background job + cancel.
        let seeded = call("POST", "/admin/mock/session-job", [
            "jobId": "job_ui_1", "title": "UI 测试后台任务", "command": "npm run dev", "status": "running",
        ])
        XCTAssertEqual(seeded.status, 200, "seed mock job: \(seeded.text)")
        XCTAssertTrue(button("timeline.sessionSettings").waitForExistence(timeout: 8), "会话设置入口")
        button("timeline.sessionSettings").tap()
        let environmentItem = app.buttons["运行环境"]
        waitFor(environmentItem, 6, "运行环境入口")
        environmentItem.tap()
        XCTAssertTrue(field("panel.environment").waitForExistence(timeout: 10), "运行环境面板")
        for t in ["工作目录", "工作区", "模型", "权限预设", "宿主"] {
            XCTAssertTrue(text(containing: t).exists, "会话面板应有 \(t)")
        }
        XCTAssertTrue(text(containing: "后台任务").exists, "会话面板 · 后台任务")
        XCTAssertTrue(text(containing: "UI 测试后台任务").waitForExistence(timeout: 10), "后台任务行/名称")
        XCTAssertTrue(text(containing: "终端会话").exists, "会话面板 · 终端")
        attach("27e-session-panel-environment-jobs")
        button("panel.job.cancel.job_ui_1").tap()
        let cancelGone = Date().addingTimeInterval(8)
        while button("panel.job.cancel.job_ui_1").exists && Date() < cancelGone { usleep(200_000) }
        XCTAssertFalse(button("panel.job.cancel.job_ui_1").exists, "取消后 running 状态消失")
        XCTAssertTrue(text(containing: "cancelled").waitForExistence(timeout: 4), "后台任务已取消")
        attach("27f-session-panel-job-cancelled")
        button("panel.close").tap()
        waitFor(field("composer.input"), 8, "关闭会话面板")
    }


    // MARK: - 0.4.10 · dsh permission presets (same options & labels, host-synced)

    func test16_permissionPresetMirrorsDshCatalogAndHostChanges() {
        launchAndPair()
        guard let did = latestDeviceId() else { XCTFail("无设备"); return }
        patchPermissions(did, ["allowToggleAuto": true, "followHost": true, "readOnly": false])
        // let the app pick up changed capabilities (foreground refresh)
        XCUIDevice.shared.press(.home)
        sleep(1)
        app.activate()
        ensureHome()
        sleep(2)

        let input = field("home.input")
        input.tap()
        input.typeText("hello")
        button("home.send").tap()
        waitFor(field("composer.input"), 10, "新建会话后进入时间线")
        waitFor(button("approve.allow"), 18, "默认 preset 的审批")
        button("approve.allow").tap()
        XCTAssertTrue(text(containing: "执行完成").waitForExistence(timeout: 20), "本轮完成")

        let capsule = button("mode.capsule")
        waitFor(capsule, 6, "权限预设控件")
        XCTAssertTrue(capsule.label.contains("工作区内修改"), "应显示 dsh workspace-write 的产品文案，实际：\(capsule.label)")
        XCTAssertFalse(capsule.label.contains("逐次确认"), "不应再出现自造的逐次确认")

        // The menu must be the host catalog, not the old ask/auto pair.
        capsule.tap()
        for option in ["仅可查看", "工作区内修改", "完全权限", "自动审查 EXP"] {
            XCTAssertTrue(app.buttons[option].waitForExistence(timeout: 5), "dsh 权限选项 \(option)")
        }
        attach("29a-permission-preset-menu")
        app.buttons["工作区内修改"].tap()
        sleep(1)

        // Switching to Full access keeps dsh's risk acknowledgement gate.
        XCTAssertTrue(selectPermissionPreset("完全权限", confirmRisk: true), "选择完全权限")
        XCTAssertTrue(waitCapsuleLabel("完全权限"), "胶囊显示完全权限，实际：\(capsule.label)")

        // Desktop changes the same session -> the app mirrors it live (no app-created mapping).
        let hostReadOnly = call("POST", "/admin/mock/session-preset", ["preset": "read-only"])
        XCTAssertEqual(hostReadOnly.status, 200, "模拟桌面端设为仅可查看: \(hostReadOnly.text)")
        let readOnlyDeadline = Date().addingTimeInterval(8)
        while !capsule.label.contains("仅可查看") && Date() < readOnlyDeadline { usleep(150_000) }
        XCTAssertTrue(capsule.label.contains("仅可查看"), "桌面端改为仅可查看后 App 应同步，实际：\(capsule.label)")

        XCTAssertTrue(selectPermissionPreset("工作区内修改"), "从仅可查看切回工作区内修改")
        XCTAssertTrue(waitCapsuleLabel("工作区内修改"), "胶囊显示工作区内修改")

        let hostFull = call("POST", "/admin/mock/session-preset", ["preset": "danger-full-access"])
        XCTAssertEqual(hostFull.status, 200, "模拟桌面端设为完全权限: \(hostFull.text)")
        let fullDeadline = Date().addingTimeInterval(8)
        while !capsule.label.contains("完全权限") && Date() < fullDeadline { usleep(150_000) }
        XCTAssertTrue(capsule.label.contains("完全权限"), "桌面端改为完全权限后 App 应同步，实际：\(capsule.label)")
        XCTAssertFalse(app.staticTexts["逐次确认"].exists, "页面不应显示自造旧模式")
        attach("29b-permission-preset-synced-full-access")

        // The experimental auto-review option from the same catalog keeps dsh's EXP badge and
        // risk-acknowledgement dialog; its approval policy remains ask (it is not the old toggle).
        XCTAssertTrue(selectPermissionPreset("自动审查 EXP", confirmRisk: true), "选择实验性自动审查")
        XCTAssertTrue(waitCapsuleLabel("自动审查"), "胶囊显示自动审查，实际：\(capsule.label)")
        XCTAssertFalse(capsule.label.contains("EXP"), "dsh composer 触发器不展示 EXP badge")
        XCTAssertTrue(selectPermissionPreset("工作区内修改"), "测试结束后恢复工作区内修改")
        XCTAssertTrue(waitCapsuleLabel("工作区内修改"), "恢复工作区内修改")
    }

    // MARK: - 0.4.11 · DSH-aligned session settings + compact process in a real new-session flow

    func test17_sessionDefaultsThemeAndCompactLiveProcess() {
        launchAndPair()
        guard let did = latestDeviceId() else { XCTFail("无设备"); return }
        patchPermissions(did, ["allowToggleAuto": true, "followHost": true, "readOnly": false, "allowInput": true])
        XCUIDevice.shared.press(.home)
        sleep(1)
        app.activate()
        ensureHome()
        sleep(2)

        // ---- settings page: new-session defaults + busy-send behavior ----
        button("home.settings").tap()
        waitFor(button("settings.back"), 10, "设置页")
        XCTAssertTrue(button("settings.row.chat").waitForExistence(timeout: 8), "设置主页新增「会话与交互」")
        XCTAssertTrue(button("settings.row.chat").label.contains("工作区内修改"), "默认权限摘要来自宿主目录")
        attach("30a-settings-with-session-row")
        button("settings.row.chat").tap()
        waitFor(button("settings.chat.back"), 8, "会话与交互二级页")
        XCTAssertTrue(text(containing: "新会话默认").waitForExistence(timeout: 6), "新会话默认分组")
        XCTAssertTrue(text(containing: "仅影响之后新建的会话").exists, "说明只影响之后新建会话")

        // Default permission: ordinary preset writes without risk gate, also works while current session stays workspace-write.
        let permMenu = button("settings.defaultPermission")
        waitFor(permMenu, 6, "默认权限选择器")
        XCTAssertTrue(permMenu.label.contains("工作区内修改"), "初始默认权限来自 catalog：\(permMenu.label)")
        permMenu.tap()
        let readOnlyOption = app.buttons["仅可查看"].firstMatch
        waitFor(readOnlyOption, 5, "默认权限选项 · 仅可查看")
        XCTAssertTrue(app.buttons["完全权限"].exists, "默认权限列出完全权限")
        XCTAssertFalse(app.buttons["自动审查 EXP"].exists, "实验性自动审查不能设为新会话默认")
        readOnlyOption.tap()
        XCTAssertTrue(waitLabelContains(permMenu, "仅可查看"), "默认权限改为仅可查看，实际：\(permMenu.label)")

        // Full access still requires the dsh-style explicit risk acknowledgement.
        permMenu.tap()
        let fullOption = app.buttons["完全权限"].firstMatch
        waitFor(fullOption, 5, "默认权限选项 · 完全权限")
        fullOption.tap()
        let ack = field("permission.confirm.ack")
        waitFor(ack, 6, "默认完全权限的风险确认")
        attach("30b-default-full-access-risk")
        ack.tap()
        let enable = button("permission.confirm.enable")
        waitFor(enable, 4, "启用默认完全权限按钮")
        enable.tap()
        XCTAssertTrue(waitLabelContains(permMenu, "完全权限", timeout: 10), "默认权限改为完全权限，实际：\(permMenu.label)")
        XCTAssertFalse(field("permission.confirm.ack").exists, "确认后风险弹层关闭")

        // Default model: host catalog picker; saves via agentDefaultModel.
        let modelMenu = button("settings.defaultModel")
        waitFor(modelMenu, 6, "默认模型选择器")
        modelMenu.tap()
        let reasoner = app.buttons["DeepSeek Reasoner"].firstMatch
        waitFor(reasoner, 6, "默认模型选项 · DeepSeek Reasoner")
        reasoner.tap()
        XCTAssertTrue(waitLabelContains(modelMenu, "DeepSeek Reasoner", timeout: 10),
                      "默认模型改为 DeepSeek Reasoner，实际：\(modelMenu.label)")

        // Busy Enter: queue instead of the app's legacy steer default.
        let steer = button("settings.busyEnter.steer")
        let queue = button("settings.busyEnter.queue")
        waitFor(steer, 5, "插话选项")
        XCTAssertTrue(waitValue(steer, "已选择"), "老用户默认保持插话")
        queue.tap()
        XCTAssertTrue(waitValue(queue, "已选择"), "切换到排队发送")
        XCTAssertTrue(waitValue(steer, ""), "插话取消选中")
        XCTAssertTrue(field("settings.busyEnter.detail").label.contains("当前轮结束后"), "说明排队语义")
        attach("30c-session-defaults-queue")

        // Back to appearance: theme gains dsh's follow-system option; keep the explicit choice local.
        button("settings.chat.back").tap()
        waitFor(button("settings.back"), 8, "返回设置主页")
        XCTAssertTrue(button("settings.row.chat").label.contains("排队发送"), "主页摘要反映发送行为")
        button("settings.row.appearance").tap()
        waitFor(button("settings.appearance.back"), 8, "外观二级页")
        let systemTheme = button("settings.theme.system")
        let darkTheme = button("settings.theme.dark")
        XCTAssertTrue(systemTheme.waitForExistence(timeout: 6), "主题新增跟随系统")
        systemTheme.tap()
        XCTAssertTrue(waitValue(systemTheme, "已选择"), "主题切到跟随系统")
        XCTAssertTrue(waitValue(darkTheme, ""), "显式深色取消选中")
        attach("30d-theme-follow-system")
        let lightTheme = button("settings.theme.light")
        lightTheme.tap()
        XCTAssertTrue(waitValue(lightTheme, "已选择"), "恢复默认浅色以便后续截图一致")
        button("settings.appearance.back").tap()
        waitFor(button("settings.back"), 8, "返回设置主页")
        button("settings.back").tap()
        waitFor(field("home.input"), 10, "返回主页")

        // Default model flows into Home (cleared remembered model) and into new sessions.
        let homeModel = button("home.model")
        waitFor(homeModel, 8, "主页模型入口")
        XCTAssertTrue(waitLabelContains(homeModel, "DeepSeek Reasoner", timeout: 8),
                      "主页跟随新的宿主默认模型，实际：\(homeModel.label)")
        attach("30e-home-model-follows-default")

        // A brand-new session inherits default full access + default reasoning model; run a slow turn.
        let homeInput = field("home.input")
        homeInput.tap()
        homeInput.typeText("slow task")
        button("home.send").tap()
        waitFor(field("composer.input"), 10, "新建会话进入时间线")
        XCTAssertTrue(waitValue(button("composer.modelMenu"), "DeepSeek Reasoner", 10),
                      "新会话采用新默认模型")
        XCTAssertFalse(button("approve.allow").exists, "新会话采用默认完全权限，不再要求审批")

        // Live compact strip: light current state + elapsed time + key-step chips, no big card.
        let liveStrip = button("timeline.steps")
        XCTAssertTrue(liveStrip.waitForExistence(timeout: 8), "运行中显示紧凑过程条")
        let liveDeadline = Date().addingTimeInterval(5)
        while Date() < liveDeadline && !(liveStrip.exists && (liveStrip.label.contains("秒") || liveStrip.label.contains("分"))) {
            usleep(160_000)
        }
        XCTAssertTrue(liveStrip.label.contains("正在") || liveStrip.label.contains("运行"),
                      "运行中应展示当前状态：\(liveStrip.label)")
        XCTAssertTrue(liveStrip.label.contains("秒") || liveStrip.label.contains("分"),
                      "运行中应展示耗时：\(liveStrip.label)")
        XCTAssertTrue(button("process.key.commands").exists, "过程条最多三项关键步骤摘要，含执行命令")
        XCTAssertFalse(text(containing: "用户发来一条指令").exists, "主会话不再大块展示思考过程")
        XCTAssertFalse(text(containing: "收到，我来执行这条指令").exists, "阶段回复不占主会话版面")
        attach("30f-live-compact-process")

        // Queue send while busy (new busyEnter setting) -> queue toast, no steer toast.
        let cin = field("composer.input")
        cin.tap()
        cin.typeText("more")
        button("composer.send").tap()
        XCTAssertTrue(text(containing: "已排队 · 当前轮结束后发送").waitForExistence(timeout: 6),
                      "排队模式下运行中发送应提示已排队")
        XCTAssertFalse(text(containing: "已插话").exists, "排队模式不应提示插话")
        attach("30g-queued-toast")

        XCTAssertTrue(text(containing: "执行完成").waitForExistence(timeout: 20), "慢任务完成")
        let doneStrip = button("timeline.steps").firstMatch
        XCTAssertTrue(waitLabelContains(doneStrip, "已完成", timeout: 10), "结束后状态条收敛为已完成：\(doneStrip.label)")
        XCTAssertTrue(doneStrip.label.contains("用时"), "完成后显示总耗时：\(doneStrip.label)")
        attach("30h-compact-process-done")

        // Restore mock host defaults for other tests (permission, model, busy send).
        ensureHome()
        button("home.settings").tap()
        waitFor(button("settings.back"), 10, "设置页 · 恢复")
        button("settings.row.chat").tap()
        waitFor(button("settings.chat.back"), 8, "会话与交互 · 恢复")
        let restorePerm = button("settings.defaultPermission")
        restorePerm.tap()
        let wsOption = app.buttons["工作区内修改"].firstMatch
        waitFor(wsOption, 5, "恢复默认权限选项")
        wsOption.tap()
        XCTAssertTrue(waitLabelContains(restorePerm, "工作区内修改", timeout: 8), "恢复默认权限")
        let restoreModel = button("settings.defaultModel")
        restoreModel.tap()
        let chatOption = app.buttons["DeepSeek Chat"].firstMatch
        waitFor(chatOption, 5, "恢复默认模型选项")
        chatOption.tap()
        XCTAssertTrue(waitLabelContains(restoreModel, "DeepSeek Chat", timeout: 8), "恢复默认模型")
        button("settings.busyEnter.steer").tap()
        XCTAssertTrue(waitValue(button("settings.busyEnter.steer"), "已选择"), "恢复插话发送")
        button("settings.chat.back").tap()
        waitFor(button("settings.back"), 8, "返回设置主页")
        button("settings.back").tap()
        waitFor(field("home.input"), 8, "返回主页")
    }

    // MARK: - 0.4.12 · turn-based history pagination + collapsed changes + plain answer layout

    func test18_historyLoadMoreAndAnswerLayout() {
        let title = "历史分页·12轮"
        let seeded = call("POST", "/admin/mock/seed-turns", ["turns": 12, "noise": 130, "title": title])
        XCTAssertEqual(seeded.status, 200, "seed multi-turn history: \(seeded.text)")

        launchAndPair()
        ensureHome()
        let row = text(containing: title)
        XCTAssertTrue(row.waitForExistence(timeout: 15), "主页出现多条历史记录的会话")
        attach("31a-home-seeded-history")
        row.firstMatch.tap()
        waitFor(field("composer.input"), 12, "进入历史会话")

        let bubbles = app.descendants(matching: .any).matching(identifier: "timeline.userBubble")
        let firstPageDeadline = Date().addingTimeInterval(15)
        while bubbles.count < 8 && Date() < firstPageDeadline { usleep(200_000) }
        XCTAssertEqual(bubbles.count, 8, "初始按整轮加载最近 8 轮用户问题")
        XCTAssertTrue(text(containing: "第 12 轮回答").waitForExistence(timeout: 10), "最新轮最终答复在主时间线")
        XCTAssertTrue(text(containing: "第 12 轮问题").waitForExistence(timeout: 6), "即使最新轮有 260+ 条工具事件，也必须一并加载其用户问题")
        attach("31b-history-initial-8-rounds")

        // Answer layout: no sparkles/avatar gutter; Markdown starts at the transcript edge.
        let answerBody = text(containing: "这是第 12 轮模型答复正文")
        XCTAssertTrue(answerBody.waitForExistence(timeout: 8), "答复正文可见")
        XCTAssertLessThan(answerBody.frame.minX, 32, "去掉星号图标后答复不再被左侧占位缩进：minX=\(answerBody.frame.minX)")
        XCTAssertGreaterThan(answerBody.frame.width, 300, "答复正文使用整行可用宽度：width=\(answerBody.frame.width)")
        attach("31c-answer-full-width")

        // Load older: button is reachable after scrolling up; one tap adds the remaining 4 rounds.
        let load = button("timeline.loadOlder")
        XCTAssertTrue(load.waitForExistence(timeout: 8), "还有更早轮次时显示加载更早的消息")
        let scroll = app.scrollViews.firstMatch
        for _ in 0..<12 where !load.isHittable { scroll.swipeDown() }
        XCTAssertTrue(load.isHittable, "加载更早按钮可点按")
        attach("31d-load-older-button")
        let before = Date()
        load.tap()
        let allDeadline = Date().addingTimeInterval(25)
        while bubbles.count < 12 && Date() < allDeadline { usleep(250_000) }
        XCTAssertEqual(bubbles.count, 12, "点按后响应并加载完剩余 4 轮，共 12 轮用户问题")
        XCTAssertLessThan(Date().timeIntervalSince(before), 25, "加载请求没有卡住")
        XCTAssertTrue(text(containing: "第 1 轮问题").waitForExistence(timeout: 8), "更早轮次的用户问题出现")
        XCTAssertTrue(text(containing: "第 1 轮回答").waitForExistence(timeout: 8), "更早轮次的答复出现")
        XCTAssertFalse(button("timeline.loadOlder").exists, "全部历史加载完后不再显示加载按钮")
        attach("31e-history-all-12-rounds")

        // The newest rounds remain present and no answer is duplicated into the user columns.
        XCTAssertTrue(text(containing: "第 12 轮回答").exists, "加载更早内容不会丢失最新答复")
        XCTAssertTrue(text(containing: "第 12 轮问题").exists, "加载更早内容不会丢失最新问题")
    }

    // MARK: - 0.4.13 · Markdown tables/tasks, attachments, voice, interactive questions, top-bar cleanup

    func test19_markdownAttachmentsVoiceAndQuestionCard() {
        let title = "能力交互测试"
        let seeded = call("POST", "/admin/mock/seed-turns", ["turns": 3, "noise": 0, "title": title])
        XCTAssertEqual(seeded.status, 200, "seed session: \(seeded.text)")
        launchAndPair(extra: ["-uitest-attachment-demo", "-uitest-voice-demo"])
        ensureHome()
        let row = text(containing: title)
        XCTAssertTrue(row.waitForExistence(timeout: 15), "主页出现测试会话")
        row.firstMatch.tap()
        waitFor(field("composer.input"), 12, "进入会话")

        // 1) Top-right permission capsule was removed; only the composer's selector remains.
        XCTAssertEqual(app.buttons.matching(identifier: "mode.capsule").count, 1,
                       "会话右上角权限入口已移除，仅输入区保留一个权限选项")

        // 2) Markdown table + task list render as blocks instead of raw pipes/checkboxes.
        XCTAssertTrue(text(containing: "✅ 完成").waitForExistence(timeout: 10), "Markdown 表格单元格被渲染")
        XCTAssertFalse(text(containing: "| 项目 |").exists, "Markdown 表格不应显示原始竖线文本")
        XCTAssertFalse(text(containing: "| --- |").exists, "Markdown 分隔行不应显示为原始文本")
        attach("32a-markdown-table")

        // 3) Attachment chip (demo picker hook) + voice dictation hook both feed the composer.
        button("composer.attach").tap()
        XCTAssertTrue(field("composer.attachment.0").waitForExistence(timeout: 8), "附件缩略 chip 出现在输入区")
        attach("32b-attachment-pending")
        button("composer.voice").tap()
        let voiceDeadline = Date().addingTimeInterval(6)
        var dictation = ""
        while Date() < voiceDeadline {
            dictation = field("composer.input").value as? String ?? ""
            if dictation.contains("请检查当前项目状态") { break }
            usleep(200_000)
        }
        XCTAssertTrue(dictation.contains("请检查当前项目状态"), "语音输入结果写入可编辑输入框：\(dictation)")
        attach("32c-voice-transcript")

        // Send with attachment; approving the mock tool lets the turn finish and shows the file name.
        button("composer.send").tap()
        XCTAssertTrue(text(containing: "📎 图片：示例截图.jpg").waitForExistence(timeout: 10), "用户气泡显示发送的附件")
        XCTAssertFalse(field("composer.attachment.0").exists, "发送后待发附件被清空")
        if button("approve.allow").waitForExistence(timeout: 10) {
            button("approve.allow").tap()
        }
        XCTAssertTrue(text(containing: "已收到附件并完成处理").waitForExistence(timeout: 20), "附件轮完成并返回结果")
        attach("32d-attachment-turn-done")

        // 4) ask_user_question: card blocks the turn; selecting an option + submitting resumes it.
        let input = field("composer.input")
        input.tap()
        input.typeText("请先问我再继续")
        button("composer.send").tap()
        XCTAssertTrue(field("question.card").waitForExistence(timeout: 12), "交互问题卡片出现")
        XCTAssertTrue(text(containing: "先处理哪一项？").waitForExistence(timeout: 5), "显示问题正文")
        XCTAssertTrue(text(containing: "确认范围").exists, "显示问题 header")
        XCTAssertFalse(button("question.submit").isEnabled, "未选择/未填写时不能提交")
        button("question.option.scope.0").tap()
        XCTAssertTrue(waitValue(button("question.option.scope.0"), "已选择"), "选项选中态")
        attach("32e-question-card")
        button("question.submit").tap()
        XCTAssertTrue(text(containing: "收到你的选择").waitForExistence(timeout: 20), "回答后原轮继续并输出最终答复")
        XCTAssertFalse(field("question.card").exists, "回答提交后问题卡片消失")
        XCTAssertTrue(text(containing: "我的回答：核心修复").waitForExistence(timeout: 8), "继续的轮次记录用户回答")
        XCTAssertTrue(text(containing: "核心修复").exists, "最终答复包含所选答案")
        attach("32f-question-answered")

        // 4b) Second question: explicit skip is a valid answer (empty batch item → model continues).
        let input2 = field("composer.input")
        input2.tap()
        input2.typeText("提问测试：这次跳过")
        button("composer.send").tap()
        XCTAssertTrue(field("question.card").waitForExistence(timeout: 12), "第二个问题卡片出现")
        XCTAssertFalse(button("question.submit").isEnabled, "跳过前未作答不可提交")
        let skip = button("question.skip.scope")
        XCTAssertTrue(skip.waitForExistence(timeout: 4), "每题提供跳过入口")
        skip.tap()
        XCTAssertTrue(waitValue(skip, "已跳过", 3), "跳过态可访问")
        XCTAssertTrue(button("question.submit").isEnabled, "跳过也是有效回答，提交按钮激活")
        attach("32g-question-skipped")
        button("question.submit").tap()
        XCTAssertTrue(text(containing: "我的回答：略过").waitForExistence(timeout: 20), "跳过后 Agent 继续并记录略过")
        XCTAssertFalse(field("question.card").exists, "跳过后问题卡片消失")
    }

    // MARK: - 0.4.13 · schedule create / edit / delete from the phone

    func test20_scheduleCreateEditDelete() {
        launchAndPair()
        ensureHome()
        button("tab.schedules").tap()
        XCTAssertTrue(text(containing: "自动触发 · 立即运行").waitForExistence(timeout: 10), "进入定时任务页")

        button("schedules.new").tap()
        XCTAssertTrue(field("schedule.editor.title").waitForExistence(timeout: 8), "新建定时任务表单")
        let titleField = field("schedule.editor.title")
        titleField.tap()
        titleField.typeText("手机新建任务")
        let promptField = field("schedule.editor.prompt")
        promptField.tap()
        promptField.typeText("检查构建状态")
        attach("33a-schedule-create-form")
        button("schedule.editor.save").tap()
        XCTAssertTrue(text(containing: "手机新建任务").waitForExistence(timeout: 15), "创建成功后列表出现新任务")
        let list = call("GET", "/admin/mock/schedules").json?["items"] as? [[String: Any]] ?? []
        let created = list.last { ($0["title"] as? String) == "手机新建任务" }
        XCTAssertNotNil(created, "mock 宿主收到新建任务")
        let sid = created?["id"] as? String ?? ""
        XCTAssertFalse(sid.isEmpty, "新任务有 id")
        XCTAssertEqual(created?["kind"] as? String, "daily", "默认每天规则")
        XCTAssertTrue(field("schedule.row.\(sid)").waitForExistence(timeout: 8), "新任务行可见")
        attach("33b-schedule-created")

        // Edit: switch the created task from daily to weekly Tuesday, preserving title/prompt.
        button("schedule.edit.\(sid)").tap()
        XCTAssertTrue(field("schedule.editor.title").waitForExistence(timeout: 8), "编辑表单")
        button("schedule.editor.kind.weekly").tap()
        button("schedule.editor.weekday.2").tap()
        attach("33c-schedule-edit-form")
        button("schedule.editor.save").tap()
        XCTAssertTrue(text(containing: "已保存定时任务").waitForExistence(timeout: 12), "编辑保存成功")
        let editedList = call("GET", "/admin/mock/schedules").json?["items"] as? [[String: Any]] ?? []
        let edited = editedList.last { ($0["id"] as? String) == sid }
        XCTAssertEqual(edited?["kind"] as? String, "weekly", "编辑后规则变为每周")
        XCTAssertEqual(edited?["title"] as? String, "手机新建任务", "编辑保留标题")
        XCTAssertEqual(edited?["prompt"] as? String, "检查构建状态", "编辑保留指令")
        let weekdays = edited?["weekdays"] as? [Int] ?? []
        XCTAssertTrue(weekdays.contains(2), "周二被选中：\(weekdays)")
        attach("33d-schedule-edited")

        button("schedule.delete.\(sid)").tap()
        let deleteConfirm = app.buttons["删除「手机新建任务」"]
        XCTAssertTrue(deleteConfirm.waitForExistence(timeout: 6), "删除确认")
        deleteConfirm.tap()
        let gone = Date().addingTimeInterval(12)
        while field("schedule.row.\(sid)").exists && Date() < gone { usleep(200_000) }
        XCTAssertFalse(field("schedule.row.\(sid)").exists, "删除后手机新建任务消失")
        attach("33e-schedule-deleted")
    }

    // MARK: - 0.4.14 · notification settings (system status + per-type switches)

    func test21_notificationSettingsStatusAndTypeToggles() {
        launchAndPair(extra: ["-uitest-notify-denied"])
        ensureHome()
        button("home.settings").tap()
        waitFor(button("settings.back"), 10, "设置页")

        let row = button("settings.row.notifications")
        XCTAssertTrue(row.waitForExistence(timeout: 8), "设置主页出现「消息通知」入口")
        XCTAssertTrue(row.label.contains("未开启"), "系统通知关闭时主页摘要显示未开启：\(row.label)")
        attach("34a-settings-notifications-row")
        row.tap()

        waitFor(button("settings.notifications.back"), 8, "消息通知二级页")
        let status = field("settings.notifications.status")
        XCTAssertTrue(status.waitForExistence(timeout: 6), "显示当前 App 通知状态")
        XCTAssertEqual(status.label, "未开启", "未授权时显示未开启")
        XCTAssertTrue(text(containing: "当前 App 通知未打开").exists, "说明当前通知未打开")
        let openBtn = button("settings.notifications.open")
        XCTAssertTrue(openBtn.exists, "未打开时提供打开按钮")
        XCTAssertTrue(openBtn.label.contains("去系统设置打开"), "已拒绝时按钮去系统设置：\(openBtn.label)")

        func switchOn(_ type: String) -> Bool {
            let v = app.switches["settings.notify.type.\(type)"].value as? String ?? ""
            return v == "1" || v == "已开启"
        }
        for type in ["taskResult", "taskConfirmation", "scheduledTask"] {
            let sw = app.switches["settings.notify.type.\(type)"]
            XCTAssertTrue(sw.waitForExistence(timeout: 5), "通知类型开关存在：\(type)")
            XCTAssertTrue(switchOn(type), "通知类型默认开启：\(type)")
        }
        XCTAssertTrue(text(containing: "任务结果通知").exists, "显示任务结果通知")
        XCTAssertTrue(text(containing: "任务待确认通知").exists, "显示任务待确认通知")
        XCTAssertTrue(text(containing: "定时任务通知").exists, "显示定时任务通知")
        attach("34b-notifications-off-with-types")

        // Opening from the page returns to an enabled state (UI-test path simulates granting
        // in system Settings; the real path opens the app's system Settings page).
        openBtn.tap()
        let enabledDeadline = Date().addingTimeInterval(6)
        while (status.label != "已开启") && Date() < enabledDeadline { usleep(200_000) }
        XCTAssertEqual(status.label, "已开启", "打开后显示已开启")
        XCTAssertFalse(button("settings.notifications.open").exists, "已开启后不再显示打开按钮")
        XCTAssertTrue(text(containing: "当前 App 通知已打开").exists, "说明通知已打开")
        attach("34c-notifications-enabled")

        // Turn off 任务结果通知 only; other types stay on and the main-page summary reflects it.
        app.switches["settings.notify.type.taskResult"].tap()
        let offDeadline = Date().addingTimeInterval(6)
        while switchOn("taskResult") && Date() < offDeadline { usleep(200_000) }
        XCTAssertFalse(switchOn("taskResult"), "任务结果通知可关闭")
        XCTAssertTrue(switchOn("taskConfirmation"), "关闭一类不影响任务待确认通知")
        XCTAssertTrue(switchOn("scheduledTask"), "关闭一类不影响定时任务通知")
        attach("34d-notification-result-off")

        button("settings.notifications.back").tap()
        XCTAssertTrue(row.waitForExistence(timeout: 6), "返回设置主页")
        XCTAssertTrue(row.label.contains("已开启 · 2 类"), "主页摘要反映开启类型数：\(row.label)")
        row.tap()
        waitFor(button("settings.notifications.back"), 6, "再次进入消息通知")
        XCTAssertFalse(switchOn("taskResult"), "重新进入后关闭态仍保持")
    }

    // MARK: - 0.4.14 · scheduled task delivery raises the scheduled notification path

    func test22_scheduledTaskDeliveryNotice() {
        launchAndPair()
        ensureHome()
        button("tab.schedules").tap()
        XCTAssertTrue(text(containing: "自动触发 · 立即运行").waitForExistence(timeout: 10), "进入定时任务页")
        button("schedule.run.sch_daily_digest").tap()
        XCTAssertTrue(text(containing: "定时任务「每日进度摘要」已触发").waitForExistence(timeout: 12),
                      "宿主 lastDelivery 变化经 schedule/changed 广播后 App 收到定时任务通知事件")
        attach("35a-scheduled-task-notice")
    }

    // MARK: - 0.4.15 · plugin management (list / toggle / install)

    func test23_pluginManagementToggleAndInstall() {
        launchAndPair()
        ensureHome()
        button("home.settings").tap()
        waitFor(button("settings.back"), 10, "设置页")

        let row = button("settings.row.plugins")
        XCTAssertTrue(row.waitForExistence(timeout: 8), "设置主页出现「插件」入口")
        attach("36a-settings-plugin-row")
        row.tap()
        waitFor(button("plugins.back"), 8, "插件管理页")
        XCTAssertTrue(text(containing: "已安装插件").waitForExistence(timeout: 10), "已安装插件分组")
        XCTAssertTrue(text(containing: "官方可选插件").waitForExistence(timeout: 6), "官方可选插件分组")

        let noteToggle = app.switches["plugins.toggle.mock-plugin-notes"]
        XCTAssertTrue(noteToggle.waitForExistence(timeout: 8), "示例笔记插件开关")
        func isOn(_ e: XCUIElement) -> Bool {
            let v = e.value as? String ?? ""
            return v == "1" || v.lowercased() == "on"
        }
        XCTAssertFalse(isOn(noteToggle), "示例笔记插件默认关闭")
        attach("36b-plugins-list")
        noteToggle.tap()
        let onDeadline = Date().addingTimeInterval(10)
        while !isOn(noteToggle) && Date() < onDeadline { usleep(250_000) }
        XCTAssertTrue(isOn(noteToggle), "开关切换到已启用")
        let afterToggle = call("GET", "/admin/mock/plugins").json?["plugins"] as? [[String: Any]] ?? []
        let notes = afterToggle.first { ($0["name"] as? String) == "mock-plugin-notes" }
        XCTAssertEqual(notes?["enabled"] as? Bool, true, "mock 宿主收到启用结果")
        attach("36c-plugin-enabled")

        // Install a new bundle: inspect first, then install & enable; the list refreshes.
        button("plugins.install").tap()
        let specField = field("plugin.install.spec")
        XCTAssertTrue(specField.waitForExistence(timeout: 8), "安装表单")
        specField.tap()
        specField.typeText("mock-plugin-demo")
        if app.buttons["plugin.install.keyboard.done"].waitForExistence(timeout: 3) {
            app.buttons["plugin.install.keyboard.done"].tap()
        }
        button("plugin.install.inspect").tap()
        XCTAssertTrue(text(containing: "检查通过 · 可安装").waitForExistence(timeout: 10), "安装前检查通过")
        XCTAssertTrue(text(containing: "mock-plugin-demo").exists, "预览显示包名")
        attach("36d-plugin-install-preview")
        button("plugin.install.confirm").tap()
        let installedToggle = app.switches["plugins.toggle.mock-plugin-demo"]
        XCTAssertTrue(installedToggle.waitForExistence(timeout: 20), "安装完成后新插件出现在列表")
        XCTAssertTrue(installedToggle.exists, "新插件开关存在")
        let afterInstall = call("GET", "/admin/mock/plugins").json?["plugins"] as? [[String: Any]] ?? []
        let demo = afterInstall.first { ($0["name"] as? String) == "mock-plugin-demo" }
        XCTAssertEqual(demo?["installed"] as? Bool, true, "mock 宿主已安装新插件")
        XCTAssertEqual(demo?["enabled"] as? Bool, true, "安装后默认启用")
        attach("36e-plugin-installed")

        installedToggle.tap()
        let offDeadline = Date().addingTimeInterval(10)
        while isOn(installedToggle) && Date() < offDeadline { usleep(250_000) }
        XCTAssertFalse(isOn(installedToggle), "新装插件可停用")
        let afterOff = call("GET", "/admin/mock/plugins").json?["plugins"] as? [[String: Any]] ?? []
        XCTAssertEqual(afterOff.first { ($0["name"] as? String) == "mock-plugin-demo" }?["enabled"] as? Bool, false, "停用写入宿主")
        attach("36f-plugin-disabled")
    }

    // MARK: - 0.4.15 · schedules Tasks / Results switcher + history results

    func test24_scheduleTasksResultsBarAndHistory() {
        let title = "定时结果会话"
        XCTAssertEqual(call("POST", "/admin/mock/seed-turns", ["turns": 1, "noise": 0, "title": title]).status, 200)
        launchAndPair()
        ensureHome()
        button("tab.schedules").tap()
        XCTAssertTrue(text(containing: "自动触发 · 立即运行").waitForExistence(timeout: 10), "定时任务页")
        let tasksTab = button("schedules.tab.tasks")
        let resultsTab = button("schedules.tab.results")
        XCTAssertTrue(tasksTab.waitForExistence(timeout: 8), "顶部横条 · 任务")
        XCTAssertTrue(resultsTab.exists, "顶部横条 · 结果")
        XCTAssertTrue(tasksTab.isSelected, "默认选中任务")
        XCTAssertTrue(field("schedule.row.sch_daily_digest").waitForExistence(timeout: 8), "任务页展示现有定时任务")
        attach("37a-schedules-tasks-tab")

        resultsTab.tap()
        XCTAssertTrue(text(containing: "最近运行").waitForExistence(timeout: 10), "切到结果页")
        XCTAssertTrue(resultsTab.isSelected, "结果 tab 选中")
        XCTAssertTrue(field("schedule.result.0").waitForExistence(timeout: 8), "历史运行结果列表")
        XCTAssertTrue(text(containing: "工作区健康检查").exists, "历史结果包含健康检查任务")
        XCTAssertTrue(text(containing: "每日进度摘要").exists, "历史结果包含每日摘要任务")
        XCTAssertTrue(text(containing: "已触发").exists, "历史结果展示触发状态")
        XCTAssertFalse(field("schedule.row.sch_daily_digest").exists, "结果页不混入任务列表")
        attach("37b-schedule-results")

        // Switching back preserves the Tasks page.
        tasksTab.tap()
        XCTAssertTrue(tasksTab.isSelected)
        XCTAssertTrue(field("schedule.row.sch_daily_digest").waitForExistence(timeout: 6), "切回任务页")

        // Tapping a history item opens the session where that delivery ran. The oldest
        // seeded delivery (每周代码审查) targets the seeded fixture session even when
        // earlier tests left newer manual-run results in the same mock.
        resultsTab.tap()
        XCTAssertTrue(field("schedule.result.1").waitForExistence(timeout: 8), "历史记录列表")
        let resultRows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "schedule.result."))
        XCTAssertGreaterThanOrEqual(resultRows.count, 4, "历史记录条数")
        resultRows.element(boundBy: resultRows.count - 1).tap()
        waitFor(field("composer.input"), 12, "打开历史结果会话")
        XCTAssertTrue(text(containing: title).waitForExistence(timeout: 8), "进入目标会话：\(title)")
        attach("37c-result-opened-session")
    }

    // MARK: - 0.4.16 · left/right edge swipe page navigation

    func test25_edgeSwipeNavigation() {
        launchAndPair()
        ensureHome()
        XCTAssertTrue(field("home.input").waitForExistence(timeout: 8), "从主页开始")

        // Right-edge swipe left: chat → schedules → settings.
        edgeSwipeForward()
        XCTAssertTrue(button("schedules.tab.tasks").waitForExistence(timeout: 8), "右缘左滑进入定时任务页")
        XCTAssertTrue(button("tab.schedules").isSelected, "底部选中定时任务")
        edgeSwipeForward()
        XCTAssertTrue(button("settings.row.chat").waitForExistence(timeout: 8), "再次右缘左滑进入设置页")
        XCTAssertTrue(button("tab.settings").isSelected, "底部选中设置")

        // Sub-page: left-edge swipe right backs out to Settings root, not another tab.
        button("settings.row.notifications").tap()
        waitFor(button("settings.notifications.back"), 8, "消息通知二级页")
        attach("38a-swipe-settings-subpage")
        edgeSwipeBack()
        XCTAssertTrue(button("settings.row.chat").waitForExistence(timeout: 6), "左缘右滑从二级页返回设置主页")
        XCTAssertFalse(button("settings.notifications.back").exists, "二级页已关闭")
        XCTAssertTrue(button("tab.settings").isSelected, "仍停留在设置主 tab")
        attach("38b-swipe-settings-root")

        // At Settings root: left-edge swipe right goes to previous main tab (Schedules).
        edgeSwipeBack()
        XCTAssertTrue(button("schedules.tab.tasks").waitForExistence(timeout: 8), "设置根页左缘右滑返回定时任务")
        XCTAssertTrue(button("tab.schedules").isSelected)

        // Schedules Results is a sub-page: left-edge swipe right goes back to Tasks first.
        button("schedules.tab.results").tap()
        XCTAssertTrue(text(containing: "最近运行").waitForExistence(timeout: 8), "进入结果子页")
        edgeSwipeBack()
        XCTAssertTrue(field("schedule.row.sch_daily_digest").waitForExistence(timeout: 8), "结果子页左缘右滑返回任务子页")
        XCTAssertTrue(button("schedules.tab.tasks").isSelected, "回到任务子页")
        XCTAssertTrue(button("tab.schedules").isSelected, "没有直接退回会话 tab")

        // Tasks is the Schedules root: another left-edge swipe right goes to Chat/Home.
        edgeSwipeBack()
        XCTAssertTrue(field("home.input").waitForExistence(timeout: 8), "任务根页左缘右滑返回会话主页")
        XCTAssertTrue(button("tab.chat").isSelected)

        // Inside a session, left-edge swipe right closes the session and returns Home.
        let homeInput = field("home.input")
        homeInput.tap()
        homeInput.typeText("你好")
        button("home.send").tap()
        XCTAssertTrue(field("composer.input").waitForExistence(timeout: 12), "进入新会话")
        edgeSwipeBack()
        XCTAssertTrue(field("home.input").waitForExistence(timeout: 8), "会话页左缘右滑退回上级主页")
        XCTAssertFalse(field("composer.input").exists, "会话已关闭")
        attach("38c-swipe-session-back-home")
    }

    // MARK: - 0.4.16 · composer expands on focus and moves actions below multi-line text

    func test26_composerExpansionAndToolbarLayout() {
        let title = "输入框展开测试"
        XCTAssertEqual(call("POST", "/admin/mock/seed-turns", ["turns": 1, "noise": 0, "title": title]).status, 200)
        launchAndPair()
        if !field("composer.input").waitForExistence(timeout: 4) {
            ensureHome()
            let row = text(containing: title)
            XCTAssertTrue(row.waitForExistence(timeout: 10), "找到测试会话")
            row.firstMatch.tap()
        }
        waitFor(field("composer.input"), 12, "进入测试会话")
        let input = field("composer.input")
        usleep(500_000)

        let compactH = input.frame.height
        XCTAssertLessThan(compactH, 70, "未聚焦时空输入框保持紧凑单行：\(compactH)")
        attach("39a-composer-compact")

        input.tap()
        let expandedDeadline = Date().addingTimeInterval(4)
        while input.frame.height < compactH + 18 && Date() < expandedDeadline { usleep(100_000) }
        let expandedH = input.frame.height
        XCTAssertGreaterThan(expandedH, compactH + 18, "点击输入框后动画增高（约三行）：\(compactH) → \(expandedH)")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3), "点击后键盘出现")

        let palette = button("composer.paletteButton")
        let attachBtn = button("composer.attach")
        let voiceBtn = button("composer.voice")
        XCTAssertGreaterThanOrEqual(palette.frame.minY, input.frame.maxY - 1, "左侧按钮位于输入框下方，不在左侧形成空白列")
        XCTAssertGreaterThanOrEqual(attachBtn.frame.minY, input.frame.maxY - 1, "附件按钮位于输入框下方")
        XCTAssertGreaterThanOrEqual(voiceBtn.frame.minY, input.frame.maxY - 1, "语音按钮位于输入框下方")
        XCTAssertTrue(button("composer.send").isHittable, "发送按钮可见可点")
        attach("39b-composer-focused-expanded")

        let longText = "第一段：请检查当前项目状态并总结重点。\n第二段：列出待办事项、风险点与下一步建议。\n第三段：用简洁中文输出结果，方便在手机上完整查看输入内容。"
        input.typeText(longText)
        usleep(500_000)
        let typed = input.value as? String ?? ""
        XCTAssertTrue(typed.contains("第三段"), "多行输入完整保留在输入框：\(typed.prefix(60))")
        let multiH = input.frame.height
        XCTAssertGreaterThanOrEqual(multiH, expandedH - 2, "多行文字使输入框继续增长或保持高度：\(multiH)")
        XCTAssertGreaterThanOrEqual(multiH, 76, "文字较多时输入框保留多行高度：\(multiH)")
        XCTAssertGreaterThanOrEqual(palette.frame.minY, input.frame.maxY - 1, "文字过多时按钮仍在下方，左侧无多余留白")
        XCTAssertGreaterThanOrEqual(attachBtn.frame.minY, input.frame.maxY - 1)
        XCTAssertGreaterThanOrEqual(voiceBtn.frame.minY, input.frame.maxY - 1)
        attach("39c-composer-multiline-toolbar")
    }

    // MARK: - 0.4.17 · session top bar (plus / settings), 运行环境, 全部产物, pin

    func test27_sessionTopBarSettingsPinAndAllArtifacts() {
        let title = "置顶与菜单测试"
        XCTAssertEqual(call("POST", "/admin/mock/seed-turns", ["turns": 1, "noise": 0, "title": title]).status, 200)
        launchAndPair()
        ensureHome()
        let titleRow = text(containing: title)
        XCTAssertTrue(titleRow.waitForExistence(timeout: 12), "主页出现测试会话")
        titleRow.firstMatch.tap()
        waitFor(field("composer.input"), 12, "进入测试会话")

        // Top-right: plus = new session page; gear = session settings. The old direct
        // 会话面板 button / ellipsis menu are gone.
        let newSession = button("timeline.newSession")
        let settings = button("timeline.sessionSettings")
        XCTAssertTrue(newSession.waitForExistence(timeout: 8), "右上角第一个按钮：加号新建会话")
        XCTAssertTrue(settings.waitForExistence(timeout: 8), "右上角第二个按钮：会话设置")
        XCTAssertEqual(newSession.label, "新建会话", "加号按钮语义")
        XCTAssertEqual(settings.label, "会话设置")
        XCTAssertFalse(button("timeline.panel").exists, "旧会话面板按钮已移除")
        attach("40a-session-topbar")

        // Settings menu: 运行环境 / 结果文件（全部产物） / 重命名 / 导出 Markdown /
        // 置顶会话 / 归档并返回; removed clutter is gone.
        settings.tap()
        let environmentItem = app.buttons["运行环境"]
        XCTAssertTrue(environmentItem.waitForExistence(timeout: 8), "运行环境入口")
        XCTAssertTrue(app.buttons["结果文件（全部产物）"].exists, "结果文件（全部产物）入口")
        XCTAssertTrue(app.buttons["重命名"].exists, "重命名入口")
        XCTAssertTrue(app.buttons["导出 Markdown"].exists, "导出 Markdown 入口")
        XCTAssertTrue(app.buttons["置顶会话"].exists, "置顶会话入口")
        XCTAssertTrue(app.buttons["归档并返回"].exists, "归档并返回入口")
        XCTAssertFalse(app.buttons["任务与终端"].exists, "任务与终端不再占用会话设置（改由运行环境进入）")
        XCTAssertFalse(app.buttons["刷新时间线"].exists, "旧刷新时间线入口已移除")
        attach("40b-session-settings-menu")

        // 运行环境 (formerly 会话面板)
        environmentItem.tap()
        XCTAssertTrue(field("panel.environment").waitForExistence(timeout: 10), "打开运行环境面板")
        XCTAssertTrue(text(containing: "运行环境").waitForExistence(timeout: 5), "运行环境标题")
        attach("40c-run-environment")
        button("panel.close").tap()
        waitFor(field("composer.input"), 8, "关闭运行环境")
        XCTAssertFalse(field("panel.environment").exists)

        // 结果文件（全部产物）: opens FileViewer on the 结果与产物 tab with every result/artifact.
        settings.tap()
        let artifactsItem = app.buttons["结果文件（全部产物）"]
        XCTAssertTrue(artifactsItem.waitForExistence(timeout: 8), "结果文件入口")
        artifactsItem.tap()
        XCTAssertTrue(button("viewer.back").waitForExistence(timeout: 10), "打开结果文件页")
        XCTAssertTrue(text(containing: "结果与产物").waitForExistence(timeout: 8), "默认定位结果与产物页")
        XCTAssertTrue(button("viewer.tab.结果").exists, "结果分段")
        XCTAssertTrue(text(containing: "产物").exists, "展示全部产物区域")
        attach("40d-results-all-artifacts")
        button("viewer.back").tap()
        waitFor(field("composer.input"), 8, "返回会话")

        // Pin: host pin set gets the id, list badge shows; unpin reverses both.
        settings.tap()
        let pinItem = app.buttons["置顶会话"]
        XCTAssertTrue(pinItem.waitForExistence(timeout: 8), "置顶会话菜单项")
        pinItem.tap()
        var pinnedEntry: [String: Any]?
        let pinDeadline = Date().addingTimeInterval(8)
        while Date() < pinDeadline {
            let sessions = (call("GET", "/admin/mock/pins").json?["sessions"] as? [[String: Any]]) ?? []
            pinnedEntry = sessions.first { ($0["title"] as? String) == title && ($0["pinned"] as? Bool) == true }
            if pinnedEntry != nil { break }
            usleep(200_000)
        }
        XCTAssertNotNil(pinnedEntry, "mock 宿主置顶集合包含该会话")
        let pinnedSid = pinnedEntry?["sessionId"] as? String ?? ""
        XCTAssertFalse(pinnedSid.isEmpty, "取得置顶会话 id")
        XCTAssertTrue(field("timeline.pinnedBadge").waitForExistence(timeout: 6), "时间线标题显示置顶标记")
        attach("40e-session-pinned")

        settings.tap()
        let unpinItem = app.buttons["取消置顶"]
        XCTAssertTrue(unpinItem.waitForExistence(timeout: 8), "已置顶时菜单显示取消置顶")
        unpinItem.tap()
        let unpinDeadline = Date().addingTimeInterval(8)
        var isStillPinned = true
        while Date() < unpinDeadline {
            let sessions = (call("GET", "/admin/mock/pins").json?["sessions"] as? [[String: Any]]) ?? []
            isStillPinned = sessions.first { ($0["sessionId"] as? String) == pinnedSid }?["pinned"] as? Bool == true
            if !isStillPinned { break }
            usleep(200_000)
        }
        XCTAssertFalse(isStillPinned, "取消置顶写回宿主")
        let badgeGone = Date().addingTimeInterval(5)
        while field("timeline.pinnedBadge").exists && Date() < badgeGone { usleep(150_000) }
        XCTAssertFalse(field("timeline.pinnedBadge").exists, "取消置顶后标题标记消失")

        // Pin again, then use the plus button: it goes to the new-session Home page and the
        // pinned session is marked in the recent list.
        settings.tap()
        XCTAssertTrue(app.buttons["置顶会话"].waitForExistence(timeout: 8))
        app.buttons["置顶会话"].tap()
        let rePinDeadline = Date().addingTimeInterval(8)
        var rePinned = false
        while Date() < rePinDeadline {
            let sessions = (call("GET", "/admin/mock/pins").json?["sessions"] as? [[String: Any]]) ?? []
            rePinned = sessions.first { ($0["sessionId"] as? String) == pinnedSid }?["pinned"] as? Bool == true
            if rePinned { break }
            usleep(200_000)
        }
        XCTAssertTrue(rePinned, "再次置顶写入宿主")
        newSession.tap()
        XCTAssertTrue(field("home.input").waitForExistence(timeout: 10), "加号进入新会话页面")
        XCTAssertFalse(field("composer.input").exists, "已离开当前会话")
        XCTAssertTrue(field("home.pinned.\(pinnedSid)").waitForExistence(timeout: 8), "主页该会话行显示置顶标记")
        attach("40f-home-pinned-marker")

        // Reopen and archive & return through the settings menu.
        text(containing: title).firstMatch.tap()
        waitFor(field("composer.input"), 12, "重新进入测试会话")
        settings.tap()
        let archiveItem = app.buttons["归档并返回"]
        XCTAssertTrue(archiveItem.waitForExistence(timeout: 8), "归档并返回入口")
        archiveItem.tap()
        XCTAssertTrue(field("home.input").waitForExistence(timeout: 10), "归档后返回主页")
        let archiveDeadline = Date().addingTimeInterval(8)
        var archived = false
        while Date() < archiveDeadline {
            let sessions = (call("GET", "/admin/mock/pins").json?["sessions"] as? [[String: Any]]) ?? []
            archived = sessions.first { ($0["sessionId"] as? String) == pinnedSid }?["archived"] as? Bool == true
            if archived { break }
            usleep(200_000)
        }
        XCTAssertTrue(archived, "归档并返回写回宿主")
        let archivedPins = (call("GET", "/admin/mock/pins").json?["sessions"] as? [[String: Any]]) ?? []
        XCTAssertEqual(archivedPins.first { ($0["sessionId"] as? String) == pinnedSid }?["pinned"] as? Bool, false, "归档清除置顶")
        attach("40g-home-after-archive")
    }

    // MARK: - 0.4.18 · quiet reading surface (default light) + answer actions

    func test28_readingSurfaceDefaultLightAndAnswerActions() {
        let title = "阅读体验测试"
        let seeded = call("POST", "/admin/mock/seed-turns", ["turns": 1, "noise": 0, "title": title])
        XCTAssertEqual(seeded.status, 200, "seed reading fixture")
        launchAndPair()
        ensureHome()
        let row = text(containing: title)
        XCTAssertTrue(row.waitForExistence(timeout: 12), "主页出现测试会话")
        row.firstMatch.tap()
        waitFor(field("composer.input"), 12, "进入测试会话")
        XCTAssertTrue(field("timeline.assistant").waitForExistence(timeout: 10), "回答正文")

        // Answer actions: local copy / read aloud (TTS) / share, quiet icon row under the answer.
        let copy = button("answer.copy")
        let speak = button("answer.readAloud")
        let share = button("answer.share")
        XCTAssertTrue(copy.waitForExistence(timeout: 8), "回答操作行 · 复制")
        XCTAssertTrue(speak.exists, "回答操作行 · 朗读")
        XCTAssertTrue(share.exists, "回答操作行 · 分享")
        attach("41a-reading-surface-light")

        copy.tap()
        XCTAssertTrue(waitValue(copy, "已复制", 4), "点按复制后显示已复制反馈")
        attach("41b-answer-copied")

        // Read aloud starts local TTS and toggles to stop; tapping again stops immediately.
        speak.tap()
        XCTAssertTrue(waitValue(speak, "朗读中", 4), "点按朗读进入朗读中状态")
        attach("41c-answer-reading-aloud")
        speak.tap()
        XCTAssertTrue(waitValue(speak, "", 4), "再次点按停止朗读")
        XCTAssertTrue(share.isHittable || share.exists, "分享入口保留")

        // The light reading surface is the new-install default (Settings → 外观).
        button("timeline.newSession").tap()
        waitFor(field("home.input"), 10, "加号返回主页")
        button("home.settings").tap()
        waitFor(button("settings.back"), 10, "设置页")
        button("settings.row.appearance").tap()
        waitFor(button("settings.appearance.back"), 8, "外观页")
        XCTAssertTrue(waitValue(button("settings.theme.light"), "已选择"), "新安装默认浅色主题")
        attach("41d-default-light-appearance")
        button("settings.appearance.back").tap()
        waitFor(button("settings.back"), 8, "返回设置")
        button("settings.back").tap()
        waitFor(field("home.input"), 8, "返回主页")

        // Same quiet reading hierarchy on the optional refined dark theme.
        button("home.settings").tap()
        waitFor(button("settings.back"), 10, "设置页（切深色）")
        button("settings.row.appearance").tap()
        waitFor(button("settings.appearance.back"), 8, "外观页（切深色）")
        button("settings.theme.dark").tap()
        XCTAssertTrue(waitValue(button("settings.theme.dark"), "已选择"), "切到深色主题")
        button("settings.appearance.back").tap()
        waitFor(button("settings.back"), 8, "返回设置（深色）")
        button("settings.back").tap()
        waitFor(field("home.input"), 8, "返回主页（深色）")
        let rowAgain = text(containing: title)
        XCTAssertTrue(rowAgain.waitForExistence(timeout: 8), "主页仍能看到测试会话")
        rowAgain.firstMatch.tap()
        waitFor(field("composer.input"), 12, "深色主题下重进会话")
        XCTAssertTrue(button("answer.copy").waitForExistence(timeout: 8), "深色下回答操作行可用")
        attach("41e-reading-surface-dark")
    }

    // MARK: - 0.4.19 · P2 global consistency screens (home / drawer / schedules / settings / plugins)

    func test29_globalConsistencyScreens() {
        let title = "全局一致性测试"
        let seeded = call("POST", "/admin/mock/seed-turns", ["turns": 2, "noise": 0, "title": title])
        XCTAssertEqual(seeded.status, 200, "seed home fixture")
        launchAndPair()
        ensureHome()
        XCTAssertTrue(field("home.input").waitForExistence(timeout: 10), "主页")
        XCTAssertTrue(button("home.groups").exists, "主页分组钮")
        XCTAssertTrue(button("home.settings").exists, "主页设置钮")
        attach("42a-home-light")

        // Groups drawer on the neutral light theme.
        button("home.groups").tap()
        XCTAssertTrue(button("groups.close").waitForExistence(timeout: 8), "分组抽屉")
        attach("42b-groups-drawer-light")
        if button("group.ws:ws_mock").exists { button("group.ws:ws_mock").tap(); usleep(350_000) }
        attach("42b2-groups-drawer-expanded")
        button("groups.close").tap()

        // Schedules tasks + results (top pill, segmented capsule, borderless cards).
        button("tab.schedules").tap()
        XCTAssertTrue(field("schedule.row.sch_daily_digest").waitForExistence(timeout: 10), "定时任务")
        attach("42c-schedules-tasks-light")
        button("schedules.tab.results").tap()
        XCTAssertTrue(text(containing: "最近运行").waitForExistence(timeout: 10), "定时结果")
        attach("42d-schedule-results-light")
        button("schedules.tab.tasks").tap()

        // Settings: borderless grouped cards, neutral rows, appearance + plugins.
        button("tab.settings").tap()
        waitFor(button("settings.back"), 10, "设置")
        attach("42e-settings-light")
        button("settings.row.appearance").tap()
        waitFor(button("settings.appearance.back"), 8, "外观")
        attach("42f-appearance-light")
        button("settings.appearance.back").tap()
        waitFor(button("settings.back"), 8, "设置主页")
        button("settings.row.plugins").tap()
        XCTAssertTrue(text(containing: "已安装插件").waitForExistence(timeout: 10), "插件页")
        attach("42g-plugins-light")
        button("plugins.back").tap()
        waitFor(button("settings.back"), 8, "设置主页")
        button("settings.back").tap()
        XCTAssertTrue(field("home.input").waitForExistence(timeout: 8), "返回主页")
    }

    // MARK: - 0.4.20 · pending question visibility outside its session, custom free-text answer, skip/reopen

    func test30_pendingQuestionAlertReopenAndCustomAnswer() {
        launchAndPair()
        ensureHome()
        let homeInput = field("home.input")
        XCTAssertTrue(homeInput.waitForExistence(timeout: 10), "主页输入框")
        homeInput.tap()
        homeInput.typeText("提问测试：稍后补充信息")
        button("home.send").tap()
        XCTAssertTrue(field("question.card").waitForExistence(timeout: 12), "本轮提问卡片出现在会话内")
        XCTAssertTrue(text(containing: "等待回答").waitForExistence(timeout: 6), "顶栏状态提示等待回答")
        attach("43a-question-card")

        // Leave the session for Home while the Agent is still blocked on the question.
        button("timeline.newSession").tap()
        XCTAssertTrue(field("home.input").waitForExistence(timeout: 10), "回到主页")
        let alert = button("question.alert.open")
        XCTAssertTrue(alert.waitForExistence(timeout: 6), "问题等待回答时主页显示全局提醒，运行不会看起来卡住")
        XCTAssertTrue(text(containing: "等待回答").exists, "主页活跃会话显示等待回答")
        attach("43b-question-alert-home")

        // One tap brings the user back to the waiting session/card.
        alert.tap()
        let card = field("question.card")
        XCTAssertTrue(card.waitForExistence(timeout: 10), "点击提醒回到会话并显示问题卡")
        XCTAssertTrue(text(containing: "先处理哪一项？").waitForExistence(timeout: 5), "问题正文仍在")
        attach("43c-question-card-reopened")

        // Answer with free-form text only (no option selected): supplement information and submit.
        let custom = field("question.custom.scope")
        XCTAssertTrue(custom.waitForExistence(timeout: 4), "可输入补充信息")
        custom.tap()
        custom.typeText("先做稳定性")
        XCTAssertTrue(((custom.value as? String) ?? "").contains("先做稳定性"), "自定义答案输入成功")
        let submit = button("question.submit")
        XCTAssertTrue(submit.isEnabled, "只填写补充信息即可提交")
        if !submit.isHittable { app.keyboards.firstMatch.swipeDown(); usleep(500_000) }
        submit.tap()
        XCTAssertTrue(text(containing: "我的回答：先做稳定性").waitForExistence(timeout: 20), "自定义回答送达并继续原轮")
        XCTAssertFalse(field("question.card").exists, "自定义回答后卡片消失")
        XCTAssertFalse(button("question.alert.open").exists, "回答后全局提醒消失")
        attach("43d-question-custom-answered")
    }

    // MARK: - 0.4.21 · enabled task-result notification is actually scheduled on completion

    func test31_taskCompletionNotificationDeliveredWhenEnabled() {
        launchAndPair(extra: ["-uitest-notify-capture", "-uitest-notify-authorized"])
        ensureHome()
        let homeInput = field("home.input")
        XCTAssertTrue(homeInput.waitForExistence(timeout: 10), "主页输入框")
        homeInput.tap()
        homeInput.typeText("你好")
        button("home.send").tap()
        waitFor(field("composer.input"), 12, "进入新会话")

        // The mock turn asks for a tool approval first; allow it so the turn can complete.
        if button("approve.allow").waitForExistence(timeout: 12) { button("approve.allow").tap() }
        let probe = field("uitest.notification.capture")
        XCTAssertTrue(probe.waitForExistence(timeout: 6), "通知捕获探针存在（-uitest-notify-capture）")
        let deadline = Date().addingTimeInterval(25)
        var captured = ""
        while Date() < deadline {
            let value = probe.value as? String ?? ""
            captured = value.isEmpty ? probe.label : value
            if captured.contains("任务完成 ·") { break }
            usleep(250_000)
        }
        XCTAssertTrue(captured.contains("任务完成 ·"), "任务完成后应生成通知（已开启任务结果通知）：\(captured)")
        XCTAssertFalse(captured.contains(" || "), "同一完成（本地 turn/end 与全局 task_finished）只通知一次：\(captured)")
        attach("44a-task-completion-notification")
        XCTAssertFalse(field("question.card").exists, "本轮没有待回答问题")
    }

    // MARK: - 0.4.25 · iPad DSH-style persistent sidebar, resizable width, no bottom tabs

    func test32_ipadAdaptiveLayout() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad-only layout acceptance")
        let alpha = "侧边栏会话甲"
        let beta = "侧边栏会话乙"
        let seedA = call("POST", "/admin/mock/seed-turns", [
            "turns": 1, "noise": 0, "title": alpha,
            "lastAnswer": "会话甲的回复正文", "prompt": "打开会话甲",
        ])
        XCTAssertEqual(seedA.status, 200, "seed sidebar session A: \(seedA.text)")
        let seedB = call("POST", "/admin/mock/seed-turns", [
            "turns": 1, "noise": 0, "title": beta,
            "lastAnswer": "会话乙的回复正文", "prompt": "打开会话乙",
        ])
        XCTAssertEqual(seedB.status, 200, "seed sidebar session B: \(seedB.text)")

        launch(reset: true)
        waitFor(field("pair.host"), 15, "配对页")
        let win = app.windows.firstMatch.frame
        XCTAssertGreaterThan(win.width, 700, "iPad 窗口宽度")
        let hostField = field("pair.host").frame
        XCTAssertLessThan(hostField.minX, 80, "配对页应使用 iPad 全宽，不再收窄成 620pt 居中列：\(hostField)")
        XCTAssertGreaterThan(hostField.maxX, win.width - 80, "配对页右侧应铺满：\(hostField)")
        XCTAssertGreaterThan(hostField.width, win.width * 0.8, "配对输入区应占 iPad 可用宽度：\(hostField)")
        attach("45a-ipad-pairing")

        pairDevice()
        sleep(1)
        ensureHome()
        waitFor(field("home.input"), 10, "主页输入框")

        // Persistent DSH-style sidebar: brand, new session, chat/schedule/settings rows,
        // seeded sessions and the resize handle are all visible on Home after pairing.
        XCTAssertTrue(button("pad.sidebar.newSession").exists, "侧边栏新建会话")
        XCTAssertTrue(button("pad.sidebar.tab.chat").exists, "侧边栏会话任务")
        XCTAssertTrue(button("pad.sidebar.tab.schedules").exists, "侧边栏定时任务")
        XCTAssertTrue(button("pad.sidebar.tab.settings").exists, "侧边栏设置")
        XCTAssertFalse(button("tab.chat").exists, "iPad 底部会话任务栏应已移除")
        XCTAssertFalse(button("tab.schedules").exists, "iPad 底部定时任务栏应已移除")
        XCTAssertFalse(button("tab.settings").exists, "iPad 底部设置栏应已移除")
        XCTAssertFalse(button("home.groups").exists, "iPad 不应再显示旧的分组抽屉按钮")
        XCTAssertFalse(button("home.settings").exists, "iPad 设置入口已在侧边栏")
        XCTAssertTrue(button("pad.sidebar.tab.chat").isSelected, "会话任务为默认选中项")
        waitFor(field("pad.sidebar.session.\(alpha)"), 12, "侧边栏会话甲")
        waitFor(field("pad.sidebar.session.\(beta)"), 12, "侧边栏会话乙")
        let settingsRow = button("pad.sidebar.tab.settings").frame
        let sidebarWidth = settingsRow.maxX + 8
        XCTAssertEqual(sidebarWidth, PadSidebarWidth.default, accuracy: 5, "侧边栏默认宽度为 280pt")
        XCTAssertTrue(field("pad.sidebar.resizer").exists, "侧边栏边界线应可拖拽")

        // Home uses the remaining content pane, not the full window.
        let homeInput = field("home.input").frame
        XCTAssertGreaterThan(homeInput.minX, sidebarWidth, "主页应位于侧边栏右侧：\(homeInput)")
        XCTAssertLessThan(homeInput.minX, sidebarWidth + 70, "主页应紧贴主内容区左边距：\(homeInput)")
        XCTAssertGreaterThan(homeInput.maxX, win.width - 40, "主页右侧应铺满窗口：\(homeInput)")
        XCTAssertGreaterThan(homeInput.width, (win.width - sidebarWidth) * 0.88, "主页应使用侧边栏之外的宽度")
        attach("47b-ipad-sidebar-home")

        // Tapping a session opens it in place: the sidebar must stay fixed open.
        field("pad.sidebar.session.\(alpha)").tap()
        waitFor(field("composer.input"), 12, "进入会话甲")
        XCTAssertTrue(text(containing: "会话甲的回复正文").waitForExistence(timeout: 10), "会话甲内容")
        XCTAssertTrue(field("pad.sidebar.resizer").exists, "点击会话后侧边栏仍固定打开")
        XCTAssertTrue(button("pad.sidebar.collapse").exists, "点击会话后侧边栏未收起")
        XCTAssertTrue(field("pad.sidebar.session.\(alpha)").isSelected, "当前会话应在侧边栏选中")
        let composer = field("composer.input").frame
        XCTAssertGreaterThan(composer.minX, sidebarWidth, "时间线应位于侧边栏右侧：\(composer)")
        XCTAssertLessThan(composer.minX, sidebarWidth + 70, "时间线左边距：\(composer)")
        XCTAssertGreaterThan(composer.maxX, win.width - 40, "时间线右侧应铺满窗口：\(composer)")
        XCTAssertGreaterThan(composer.width, (win.width - sidebarWidth) * 0.88, "时间线应使用剩余宽度")
        attach("47c-ipad-sidebar-timeline")

        // Switching sessions from the sidebar keeps it in place too.
        field("pad.sidebar.session.\(beta)").tap()
        XCTAssertTrue(text(containing: "会话乙的回复正文").waitForExistence(timeout: 12), "切换会话乙")
        XCTAssertTrue(field("pad.sidebar.session.\(beta)").isSelected, "会话乙应为当前项")
        XCTAssertTrue(field("pad.sidebar.resizer").exists, "切换会话后侧边栏仍保留")
        // Let the post-load session refresh settle before the next sidebar tap (XCUITest
        // can otherwise drop a tap that lands mid SwiftUI state update).
        sleep(1)

        // Sidebar destinations: schedules + settings open in the right pane.
        button("pad.sidebar.tab.schedules").tap()
        waitFor(field("schedule.row.sch_daily_digest"), 10, "定时任务")
        XCTAssertTrue(button("pad.sidebar.tab.schedules").isSelected, "定时任务应高亮")
        XCTAssertTrue(field("pad.sidebar.resizer").exists, "定时任务页仍显示侧边栏")
        let schedRow = field("schedule.row.sch_daily_digest").frame
        XCTAssertGreaterThan(schedRow.minX, sidebarWidth + 10, "定时任务内容应位于侧边栏右侧：\(schedRow)")
        let schedDelete = button("schedule.delete.sch_daily_digest").frame
        XCTAssertGreaterThan(schedDelete.maxX, win.width - 50, "定时任务行应铺满主内容区右侧：\(schedDelete)")
        attach("47d-ipad-sidebar-schedules")

        button("pad.sidebar.tab.settings").tap()
        waitFor(button("settings.back"), 10, "设置")
        XCTAssertTrue(button("pad.sidebar.tab.settings").isSelected, "设置应高亮")
        let row = button("settings.row.appearance").frame
        XCTAssertGreaterThan(row.minX, sidebarWidth, "设置内容应位于侧边栏右侧：\(row)")
        XCTAssertLessThan(row.minX, sidebarWidth + 80, "设置内容左边距：\(row)")
        XCTAssertGreaterThan(row.maxX, win.width - 40, "设置内容右侧应铺满主内容区：\(row)")
        XCTAssertGreaterThan(row.width, (win.width - sidebarWidth) * 0.85, "设置页应使用剩余宽度")
        attach("47e-ipad-sidebar-settings")

        // Collapse to the 56pt DSH rail and expand again; expanded width is restored.
        button("pad.sidebar.collapse").tap()
        sleep(1)
        XCTAssertTrue(button("pad.sidebar.expand").waitForExistence(timeout: 5), "收起后显示侧边栏展开钮")
        XCTAssertFalse(button("pad.sidebar.collapse").exists, "收起后不再显示收起钮")
        XCTAssertFalse(field("pad.sidebar.resizer").exists, "收起后不显示 resize handle")
        let collapsedRow = button("settings.row.appearance").frame
        XCTAssertLessThan(collapsedRow.minX, 120, "56pt rail 收起后主内容左移：\(collapsedRow)")
        XCTAssertGreaterThan(collapsedRow.width, win.width * 0.85, "收起后设置页占满其余宽度")
        attach("47f-ipad-sidebar-collapsed")
        button("pad.sidebar.expand").tap()
        sleep(1)
        waitFor(field("pad.sidebar.resizer"), 5, "展开后的 resize handle")
        let expandedAgain = button("pad.sidebar.tab.settings").frame.maxX + 8
        XCTAssertEqual(expandedAgain, sidebarWidth, accuracy: 6, "展开后恢复拖拽前的宽度")

        // Drag the boundary line wider; the sidebar grows and the main pane reflows.
        let handle = field("pad.sidebar.resizer")
        let dragStart = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.42))
        dragStart.press(forDuration: 0.15, thenDragTo: dragStart.withOffset(CGVector(dx: 64, dy: 0)))
        sleep(1)
        let resizedWidth = button("pad.sidebar.tab.settings").frame.maxX + 8
        XCTAssertGreaterThan(resizedWidth, sidebarWidth + 40, "拖拽边界线应增大侧边栏：\(sidebarWidth) → \(resizedWidth)")
        XCTAssertLessThanOrEqual(resizedWidth, 424, "侧边栏不应超过 420pt 上限")
        let resizedRow = button("settings.row.appearance").frame
        XCTAssertGreaterThan(resizedRow.minX, resizedWidth, "主内容应随侧边栏增宽右移：\(resizedRow)")
        XCTAssertGreaterThan(resizedRow.maxX, win.width - 40, "设置页右侧仍应铺满")
        attach("47g-ipad-sidebar-resized")

        // Landscape: sidebar width and selection survive rotation.
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(1)
        let lwin = app.windows.firstMatch.frame
        XCTAssertGreaterThan(lwin.width, win.width, "横屏窗口应更宽")
        let lsidebar = button("pad.sidebar.tab.settings").frame.maxX + 8
        XCTAssertEqual(lsidebar, resizedWidth, accuracy: 6, "旋转后保留拖拽宽度")
        let lrow = button("settings.row.appearance").frame
        XCTAssertGreaterThan(lrow.minX, lsidebar, "横屏设置内容应位于侧边栏右侧：\(lrow)")
        XCTAssertLessThan(lrow.minX, lsidebar + 80, "横屏设置左边距：\(lrow)")
        XCTAssertGreaterThan(lrow.maxX, lwin.width - 40, "横屏设置右侧应铺满主内容区：\(lrow)")
        XCTAssertGreaterThan(lrow.width, (lwin.width - lsidebar) * 0.85, "横屏设置应使用剩余宽度")
        attach("47h-ipad-sidebar-settings-landscape")

        button("pad.sidebar.tab.chat").tap()
        sleep(1)
        waitFor(field("composer.input"), 10, "横屏时间线")
        XCTAssertTrue(button("pad.sidebar.tab.chat").isSelected, "横屏会话任务应高亮")
        let lcomposer = field("composer.input").frame
        XCTAssertGreaterThan(lcomposer.minX, lsidebar, "横屏时间线应位于侧边栏右侧：\(lcomposer)")
        XCTAssertGreaterThan(lcomposer.maxX, lwin.width - 40, "横屏时间线右侧应铺满：\(lcomposer)")
        XCTAssertGreaterThan(lcomposer.width, (lwin.width - lsidebar) * 0.88, "横屏时间线应使用剩余宽度")
        attach("47i-ipad-sidebar-timeline-landscape")

        // New Session from the sidebar returns to Home; sidebar persists and Home fills remaining space.
        button("pad.sidebar.newSession").tap()
        waitFor(field("home.input"), 10, "横屏主页")
        XCTAssertTrue(field("pad.sidebar.resizer").exists, "新建会话后侧边栏仍固定打开")
        let lhome = field("home.input").frame
        XCTAssertGreaterThan(lhome.minX, lsidebar, "横屏主页应位于侧边栏右侧：\(lhome)")
        XCTAssertGreaterThan(lhome.maxX, lwin.width - 40, "横屏主页右侧应铺满：\(lhome)")
        XCTAssertGreaterThan(lhome.width, (lwin.width - lsidebar) * 0.88, "横屏主页应使用剩余宽度")
        attach("47j-ipad-sidebar-home-landscape")

        XCUIDevice.shared.orientation = .portrait
        sleep(1)
        waitFor(field("home.input"), 8, "转回竖屏主页")
        let restoredInput = field("home.input").frame
        XCTAssertGreaterThan(restoredInput.minX, resizedWidth - 4, "转回竖屏后侧边栏宽度仍保留")
        XCTAssertGreaterThan(restoredInput.maxX, win.width - 40, "转回竖屏后主页仍铺满")
    }

    private enum PadSidebarWidth {
        /// Default width from `PadLayout.sidebarDefaultWidth` (iPhone tests don't compile the app module).
        static let `default`: CGFloat = 280
    }

    // MARK: - 0.4.23 / 0.4.26 / 0.4.27 · generated-file links, inline images, direct back and full-screen photo viewer

    func test33_markdownFileLinksAndImages() {
        let title = "结果链接测试"
        let answer = """
        ## 生成结果

        ![示例图片](<samples/photo.png>)

        - [查看 Demo 脚本](<samples/demo.swift>)
        - [查看带行号的脚本](<samples/demo.swift#L3-L5>)
        - [查看 README](<README.md>)

        文件已写入 `samples/demo.swift` 和 `README.md`，可直接点按查看。
        """
        let seeded = call("POST", "/admin/mock/seed-turns", [
            "turns": 1, "noise": 0, "title": title, "lastAnswer": answer,
        ])
        XCTAssertEqual(seeded.status, 200, "seed markdown fixture: \(seeded.text)")
        launchAndPair()
        ensureHome()
        let row = text(containing: title)
        XCTAssertTrue(row.waitForExistence(timeout: 15), "主页出现链接测试会话")
        row.firstMatch.tap()
        waitFor(field("composer.input"), 12, "进入会话")
        XCTAssertTrue(field("timeline.assistant").waitForExistence(timeout: 10), "回答正文")

        // 1) Local Markdown image renders inline and opens the Photos-style full-screen viewer.
        // AssistantBlock's timeline.assistant identifier covers child buttons, so locate the
        // image card by its accessibility label (identifier `markdown.image.photo.png` remains
        // on the element for VoiceOver/debugging when not covered).
        let imageCard = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "查看图片 · 示例图片")).firstMatch
        XCTAssertTrue(scrollToHittable(imageCard, maxSwipes: 4), "Markdown 图片卡应出现且可点按")
        attach("46a-markdown-inline-image")
        imageCard.tap()
        // 0.4.27: conversation images present the Photos-style cover directly from RootView.
        // There must be no intermediate workspace/file page (old flow pushed FileViewer first).
        XCTAssertFalse(button("viewer.back").exists, "点击图片不应先进入工作区文件页")
        XCTAssertFalse(field("file.image").exists, "点击图片不应先显示文件详情页")
        let photoImage = field("photo.image")
        XCTAssertTrue(photoImage.waitForExistence(timeout: 15), "点按内嵌图片应直接打开全屏图片查看器")
        let win = app.windows.firstMatch.frame
        let photoFrame = photoImage.frame
        XCTAssertGreaterThan(photoFrame.width, win.width * 0.95,
                             "全屏图片预览应铺满窗口宽度（不受文件区/侧边栏限制）：\(photoFrame) window=\(win)")
        XCTAssertGreaterThan(photoFrame.height, win.height * 0.90,
                             "全屏图片预览应铺满窗口高度：\(photoFrame) window=\(win)")
        XCTAssertTrue(field("photo.close").exists, "全屏图片预览应有返回/关闭按钮")
        XCTAssertTrue(field("photo.share").exists, "全屏图片预览应有分享按钮")
        XCTAssertTrue(text(containing: "samples/photo.png").exists, "全屏图片预览显示文件路径")
        XCTAssertEqual(photoImage.value as? String ?? "", "100%", "全屏预览初始应适配屏幕")
        attach("46b-fullscreen-photo")
        photoImage.doubleTap()
        sleep(1)
        XCTAssertNotEqual(field("photo.image").value as? String ?? "", "100%", "双击应放大图片（Photos 风格缩放）")
        attach("46b2-photo-zoomed")
        field("photo.close").tap()
        waitFor(field("composer.input"), 10, "关闭全屏预览后直接回到会话")
        XCTAssertFalse(button("viewer.back").exists, "关闭图片全屏后不应先回到工作区")
        XCTAssertFalse(field("file.back").exists, "会话内图片不应停留在文件详情页")

        // 2) Local Markdown link opens the file inside the app (demo.swift).
        let scriptLink = app.links.matching(NSPredicate(format: "label CONTAINS %@", "查看 Demo 脚本")).firstMatch
        XCTAssertTrue(scrollToHittable(scriptLink, maxSwipes: 6), "蓝色本地文件链接应可点按")
        scriptLink.tap()
        XCTAssertTrue(text(containing: "A small Swift sample").waitForExistence(timeout: 15), "点按链接应在 App 内打开 demo.swift")
        attach("46c-markdown-link-demo-swift")
        XCTAssertTrue(field("file.back").waitForExistence(timeout: 6), "会话内直开的代码文件应有返回会话键")
        XCTAssertFalse(button("viewer.back").exists, "不应先显示工作区返回键")
        field("file.back").tap()
        waitFor(field("composer.input"), 8, "代码文件应直接回到时间线")
        XCTAssertFalse(button("viewer.back").exists, "返回后不应先到工作区")

        // 3) Link with #L line suffix opens the same file (suffix stripped, not part of path).
        let lineLink = app.links.matching(NSPredicate(format: "label CONTAINS %@", "查看带行号的脚本")).firstMatch
        if scrollToHittable(lineLink, maxSwipes: 4) {
            lineLink.tap()
            XCTAssertTrue(text(containing: "A small Swift sample").waitForExistence(timeout: 15), "带 #L 行号的本地链接也应打开文件")
            XCTAssertTrue(field("file.back").waitForExistence(timeout: 6), "行号链接应有返回会话键")
            field("file.back").tap()
            waitFor(field("composer.input"), 8, "行号链接直接回到时间线")
            XCTAssertFalse(button("viewer.back").exists, "行号链接不应先到工作区")
        } else {
            XCTFail("带行号的 Markdown 链接不可点按")
        }

        // 4) Inline-code file mention (same vocabulary/heuristic as dsh's produced-file lots)
        //    opens the file too.
        let codeLink = app.links.matching(NSPredicate(format: "label CONTAINS %@", "samples/demo.swift")).firstMatch
        if scrollToHittable(codeLink, maxSwipes: 4) {
            codeLink.tap()
            XCTAssertTrue(text(containing: "A small Swift sample").waitForExistence(timeout: 15), "inline code 文件提及应打开文件")
            attach("46d-inline-code-file-open")
            XCTAssertTrue(field("file.back").waitForExistence(timeout: 6), "inline code 文件应有返回会话键")
            field("file.back").tap()
            waitFor(field("composer.input"), 8, "inline code 文件直接回到时间线")
            XCTAssertFalse(button("viewer.back").exists, "inline code 不应先到工作区")
        } else {
            XCTFail("inline code 文件提及不可点按")
        }
    }

    // MARK: - App Store screenshot capture (opt-in; requires neutral screenshot mock)

    func test99_appStoreScreenshots() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DSH_UITEST_SCREENSHOTS"] == "1",
                          "screenshot capture only")
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let titles = ["生成产品数据周报", "重构登录模块并补充测试", "整理东京三日行程", "分析用户留存数据", "准备周五项目进度汇报"]
        let richAnswer = """
        ## 本周产品数据结论

        本周活跃与留存稳步上升：周均日活 **11,843**（+8.4%），次日留存 **45.8%**（+2.1 pt）。

        ![本周关键指标](<samples/photo.png>)

        | 指标 | 本周 | 上周 | 环比 |
        | --- | --- | --- | --- |
        | 周均日活 | 11,843 | 10,925 | +8.4% |
        | 次日留存 | 45.8% | 43.7% | +2.1 pt |
        | 平均时长 | 18m 40s | 17m 35s | +6.0% |

        **主要变化**

        - 周三搜索优化上线，DAU 达到本周峰值 12,640
        - 新用户引导改版后，首日激活率提升至 61.4%
        """

        for title in titles.reversed() {
            var body: [String: Any] = ["turns": 1, "noise": 0, "title": title]
            if title == titles[0] {
                body["lastAnswer"] = richAnswer
                body["prompt"] = "汇总本周产品数据，生成一份简洁的周报。"
            }
            let r = call("POST", "/admin/mock/seed-turns", body)
            XCTAssertEqual(r.status, 200, "seed screenshot session \(title): \(r.text)")
        }

        launchAndPair()
        ensureHome()
        XCTAssertTrue(field("home.input").waitForExistence(timeout: 10), "主页输入框")
        sleep(2)
        attach("shot01-home")

        if isPad {
            let row = field("pad.sidebar.session.\(titles[0])")
            XCTAssertTrue(row.waitForExistence(timeout: 12), "侧边栏首个会话")
            row.tap()
        } else {
            let row = text(containing: titles[0])
            XCTAssertTrue(row.waitForExistence(timeout: 12), "主页首个会话")
            row.firstMatch.tap()
        }
        waitFor(field("composer.input"), 12, "进入截图会话")
        XCTAssertTrue(text(containing: "本周产品数据结论").waitForExistence(timeout: 12), "富文本回答")
        sleep(2)
        attach("shot02-answer")

        let imageCard = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "查看图片 · 本周关键指标")).firstMatch
        if scrollToHittable(imageCard, maxSwipes: 4) {
            imageCard.tap()
            if field("photo.image").waitForExistence(timeout: 15) {
                sleep(2)
                attach("shot03-photo")
                field("photo.close").tap()
                waitFor(field("composer.input"), 10, "回到截图会话")
            }
        }

        if isPad {
            button("pad.sidebar.tab.schedules").tap()
        } else {
            button("tab.schedules").tap()
        }
        XCTAssertTrue(field("schedule.row.sch_daily_digest").waitForExistence(timeout: 12), "定时任务")
        sleep(2)
        attach("shot04-schedules")

        if isPad {
            button("pad.sidebar.tab.settings").tap()
        } else {
            button("tab.settings").tap()
        }
        waitFor(button("settings.back"), 12, "设置")
        XCTAssertTrue(button("settings.row.appearance").waitForExistence(timeout: 8), "外观入口")
        button("settings.row.appearance").tap()
        waitFor(button("settings.appearance.back"), 8, "外观页")
        sleep(2)
        attach("shot05-appearance")
    }
}
