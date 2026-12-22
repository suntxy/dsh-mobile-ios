import SwiftUI

/// 任务与终端输出（Phase 2）：后台任务列表（可取消）+ 终端会话（只读输出）。
struct JobsView: View {
    @EnvironmentObject var app: AppState

    @State private var jobs: [JobRow] = []
    @State private var terminals: [TerminalRow] = []
    @State private var loading = false
    @State private var error: String?
    @State private var cancelling: Set<String> = []
    @State private var outputTitle: String?
    @State private var outputText: String?
    @State private var loadingOutput: Set<String> = []

    struct JobRow: Identifiable, Equatable {
        var id: String
        var title: String
        var command: String?
        var status: String
        var pid: Int?
        var startedAt: Double?
        var endedAt: Double?
        var exitCode: Int?
        var isRunning: Bool { ["running", "queued", "pending", "stopping"].contains(status.lowercased()) }
    }

    struct TerminalRow: Identifiable, Equatable {
        var id: String
        var title: String
        var cwd: String?
        var running: Bool
        var cols: Int?
    }

    var body: some View {
        ZStack {
            Palette.bg.ignoresSafeArea()
            VStack(spacing: 0) {
                navBar
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if app.sessionId == nil {
                            EmptyHint(icon: "terminal", title: L10n.t("未打开会话"), detail: L10n.t("任务与终端属于当前会话，请先进入一个会话。"))
                        } else {
                            if let err = error {
                                ErrorBanner(text: err, onRetry: { Task { await load() } })
                            }
                            jobsSection
                            terminalsSection
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 36)
                }
                .refreshable { await load() }
            }
        }
        .task { await load() }
        .sheet(isPresented: Binding(get: { outputTitle != nil }, set: { if !$0 { outputTitle = nil; outputText = nil } })) {
            outputSheet
        }
    }

    // MARK: - nav

    private var navBar: some View {
        HStack(spacing: 8) {
            Button {
                app.closeRoute()
            } label: {
                HStack(spacing: 2) {
                    Image(systemName: "chevron.left").font(Font.dshScaled(size: 15, weight: .semibold))
                    Text(L10n.t("返回")).font(Font.dshScaled(size: 15))
                }
                .foregroundStyle(Palette.accentInk)
                .padding(.vertical, 6)
                .padding(.trailing, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityIdentifier("jobs.back")

            VStack(alignment: .leading, spacing: 1) {
                Text(L10n.t("任务与终端")).font(Font.dshScaled(size: 17, weight: .semibold)).foregroundStyle(Palette.text)
                if let s = app.session {
                    Text(s.title.isEmpty ? L10n.t("会话") : s.title)
                        .font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint).lineLimit(1)
                }
            }
            Spacer()
            Button {
                Task { await load() }
            } label: {
                HStack(spacing: 4) {
                    if loading { ProgressView().controlSize(.mini).tint(Palette.muted) }
                    else { Image(systemName: "arrow.clockwise").font(Font.dshScaled(size: 12, weight: .semibold)) }
                    Text(L10n.t("刷新")).font(Font.dshScaled(size: 12, weight: .semibold))
                }
                .foregroundStyle(Palette.muted)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Capsule().fill(Palette.surface2))
                .overlay(Capsule().stroke(Palette.line, lineWidth: 0.8))
            }
            .buttonStyle(PressableStyle())
            .disabled(loading)
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    // MARK: - jobs

    private var jobsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: L10n.t("后台任务"), trailing: L10n.f("%@ 个", "\(jobs.count)"))
            Card {
                VStack(alignment: .leading, spacing: 0) {
                    if loading && jobs.isEmpty {
                        loadingRow
                    } else if jobs.isEmpty {
                        EmptyHint(icon: "gearshape.2", title: L10n.t("没有后台任务"), detail: L10n.t("长命令或开发服务器会在宿主侧作为后台任务运行，这里可以查看与取消。"))
                    } else {
                        ForEach(Array(jobs.enumerated()), id: \.element.id) { idx, job in
                            jobRow(job)
                            if idx < jobs.count - 1 {
                                Rectangle().fill(Palette.line).frame(height: 0.7)
                            }
                        }
                    }
                }
            }
        }
    }

    private func jobRow(_ job: JobRow) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                StatusDot(color: job.isRunning ? Palette.green : Palette.faint, pulsing: job.isRunning)
                Text(job.title).font(Font.dshScaled(size: 13.5, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(2)
                Spacer(minLength: 4)
                Pill(text: job.status, tone: jobTone(job.status))
            }
            if let cmd = job.command, !cmd.isEmpty {
                Text(cmd).font(Typo.mono(11.5)).foregroundStyle(Palette.muted).lineLimit(2)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Palette.surface2))
            }
            HStack(spacing: 8) {
                if let pid = job.pid {
                    Text("PID \(pid)").font(Typo.mono(11)).foregroundStyle(Palette.faint)
                }
                if let st = job.startedAt {
                    Text(L10n.f("开始 %@", "\(Fmt.clockSeconds(st))")).font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint)
                }
                if let ec = job.exitCode {
                    Text("exit \(ec)").font(Typo.mono(11)).foregroundStyle(ec == 0 ? Palette.green : Palette.red)
                }
                Spacer(minLength: 4)
                if job.isRunning {
                    Button {
                        cancelJob(job)
                    } label: {
                        HStack(spacing: 4) {
                            if cancelling.contains(job.id) { ProgressView().controlSize(.mini).tint(Palette.red) }
                            else { Image(systemName: "stop.fill").font(Font.dshScaled(size: 9, weight: .bold)) }
                            Text(L10n.t("取消任务")).font(Font.dshScaled(size: 11.5, weight: .semibold))
                        }
                        .foregroundStyle(Palette.red)
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(Capsule().fill(Palette.red.opacity(0.12)))
                        .overlay(Capsule().stroke(Palette.red.opacity(0.32), lineWidth: 0.8))
                    }
                    .buttonStyle(PressableStyle())
                    .disabled(cancelling.contains(job.id))
                }
            }
        }
        .padding(.vertical, 9)
    }

    private func jobTone(_ status: String) -> Tone {
        switch status.lowercased() {
        case "running": return .green
        case "queued", "pending": return .amber
        case "failed", "error": return .red
        case "cancelled", "canceled": return .neutral
        default: return .accent
        }
    }

    // MARK: - terminals

    private var terminalsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: L10n.t("终端会话"), trailing: L10n.f("%@ 个", "\(terminals.count)"))
            Card {
                VStack(alignment: .leading, spacing: 0) {
                    if loading && terminals.isEmpty {
                        loadingRow
                    } else if terminals.isEmpty {
                        EmptyHint(icon: "terminal", title: L10n.t("没有可查看的终端"), detail: L10n.t("宿主开启交互式终端后会显示在这里；点开即可只读查看输出。"))
                    } else {
                        ForEach(Array(terminals.enumerated()), id: \.element.id) { idx, t in
                            terminalRow(t)
                            if idx < terminals.count - 1 {
                                Rectangle().fill(Palette.line).frame(height: 0.7)
                            }
                        }
                    }
                }
            }
            Text(L10n.t("终端输出为只读快照，不会向你手机回传完整 PTY 流；如需交互请使用桌面端。"))
                .font(Font.dshScaled(size: 11.5)).foregroundStyle(Palette.faint).padding(.horizontal, 4)
        }
    }

    private func terminalRow(_ t: TerminalRow) -> some View {
        Button {
            Task { await openTerminal(t) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "terminal.fill").font(Font.dshScaled(size: 12)).foregroundStyle(Palette.accentInk)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title).font(Font.dshScaled(size: 13.5, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                    if let cwd = t.cwd, !cwd.isEmpty {
                        Text(cwd).font(Typo.mono(11)).foregroundStyle(Palette.faint).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer(minLength: 4)
                if t.running { Pill(text: L10n.t("运行中"), tone: .green) }
                if loadingOutput.contains(t.id) {
                    ProgressView().controlSize(.mini).tint(Palette.muted)
                } else {
                    Image(systemName: "chevron.right").font(Font.dshScaled(size: 11, weight: .semibold)).foregroundStyle(Palette.faint)
                }
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
    }

    private var loadingRow: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).tint(Palette.muted)
            Text(L10n.t("正在加载…")).font(Font.dshScaled(size: 12.5)).foregroundStyle(Palette.muted)
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private var outputSheet: some View {
        ZStack {
            Palette.bg.ignoresSafeArea()
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text(outputTitle ?? L10n.t("终端输出")).font(Font.dshScaled(size: 15, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                    Spacer()
                    Button(L10n.t("复制")) {
                        if let t = outputText, !t.isEmpty { app.copyToPasteboard(t, label: L10n.t("终端输出已复制")) }
                    }
                    .font(Font.dshScaled(size: 12.5, weight: .semibold)).foregroundStyle(Palette.accentInk)
                    Button(L10n.t("关闭")) { outputTitle = nil; outputText = nil }
                        .font(Font.dshScaled(size: 12.5, weight: .semibold)).foregroundStyle(Palette.muted)
                }
                .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 10)
                Rectangle().fill(Palette.line).frame(height: 1)
                if let t = outputText, !t.isEmpty {
                    ScrollView([.vertical, .horizontal]) {
                        Text(t)
                            .font(Typo.mono(12))
                            .foregroundStyle(Palette.text)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(14)
                    }
                } else {
                    EmptyHint(icon: "doc.text", title: L10n.t("暂无输出"), detail: L10n.t("该终端还没有可显示的内容。"))
                        .frame(maxHeight: .infinity)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - data

    private func load() async {
        guard let sid = app.sessionId else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            async let j = app.api.jobs(sid)
            async let t = app.api.terminals(sid)
            let (rawJobs, rawTerms) = try await (j, t)
            jobs = rawJobs.map(parseJob).sorted { ($0.startedAt ?? 0) > ($1.startedAt ?? 0) }
            terminals = rawTerms.map(parseTerminal)
        } catch {
            if app.handleUnauthorizedIfNeeded(error) { return }
            self.error = app.errorText(error, action: L10n.t("加载任务与终端"))
        }
    }

    private func firstString(_ vals: [JSONValue?]) -> String? {
        for v in vals {
            if let s = v?.string, !s.isEmpty { return s }
        }
        return nil
    }

    private func firstInt(_ vals: [JSONValue?]) -> Int? {
        for v in vals {
            if let n = v?.int { return n }
        }
        return nil
    }

    private func firstDouble(_ vals: [JSONValue?]) -> Double? {
        for v in vals {
            if let n = v?.double { return n }
        }
        return nil
    }

    private func parseJob(_ v: JSONValue) -> JobRow {
        let pidText: String? = firstInt([v["pid"]]).map { String($0) }
        let id: String = firstString([v["jobId"], v["job_id"], v["id"]]) ?? pidText ?? UUID().uuidString
        let title: String = firstString([v["title"], v["name"], v["command"], v["cmd"]]) ?? L10n.f("任务 %@", "\(id.prefix(8))")
        let command: String? = firstString([v["command"], v["cmd"]])
        let exitCode: Int? = firstInt([v["exitCode"], v["exit_code"]])
        let status: String = firstString([v["status"], v["state"]]) ?? (exitCode != nil ? "exited" : "unknown")
        let startedAt: Double? = firstDouble([v["startedAt"], v["started_at"], v["createdAt"]])
        let endedAt: Double? = firstDouble([v["endedAt"], v["ended_at"]])
        return JobRow(id: id,
                      title: title,
                      command: command,
                      status: status,
                      pid: firstInt([v["pid"]]),
                      startedAt: startedAt,
                      endedAt: endedAt,
                      exitCode: exitCode)
    }

    private func parseTerminal(_ v: JSONValue) -> TerminalRow {
        let id: String = firstString([v["terminalId"], v["terminal_id"], v["tid"], v["id"]]) ?? UUID().uuidString
        let title: String = firstString([v["title"], v["name"], v["command"]]) ?? L10n.f("终端 %@", "\(id.prefix(8))")
        // HostBridge.terminals normalises dsh's terminal `state` (not `status` / `running`).
        let status: String = firstString([v["status"], v["state"]]) ?? ""
        var running: Bool = status.lowercased() == "running"
        if let b = v["running"]?.bool { running = b }
        return TerminalRow(id: id,
                           title: title,
                           cwd: firstString([v["cwd"], v["path"]]),
                           running: running,
                           cols: firstInt([v["cols"]]))
    }

    private func cancelJob(_ job: JobRow) {
        guard let sid = app.sessionId, !cancelling.contains(job.id) else { return }
        cancelling.insert(job.id)
        Task {
            do {
                _ = try await app.api.cancelJob(sid, jobId: job.id)
                app.toast(L10n.f("已请求取消任务「%@」", "\(job.title)"), tone: .amber)
                await load()
            } catch {
                if app.handleUnauthorizedIfNeeded(error) { return }
                app.toast(L10n.f("取消失败 · %@", "\(app.errorText(error, action: L10n.t("取消任务")))"), tone: .red)
            }
            cancelling.remove(job.id)
        }
    }

    private func openTerminal(_ t: TerminalRow) async {
        guard let sid = app.sessionId, !loadingOutput.contains(t.id) else { return }
        loadingOutput.insert(t.id)
        defer { loadingOutput.remove(t.id) }
        do {
            let out = try await app.api.terminalOutput(sid, tid: t.id)
            let text = extractOutputText(out)
            outputTitle = t.title
            outputText = text
        } catch {
            if app.handleUnauthorizedIfNeeded(error) { return }
            app.toast(L10n.f("读取终端输出失败 · %@", "\(app.errorText(error, action: L10n.t("查看终端")))"), tone: .red)
        }
    }

    private func extractOutputText(_ v: JSONValue) -> String {
        if let s = v.string { return s }
        let direct: [String?] = [v["output"]?.string, v["text"]?.string, v["data"]?.string, v["content"]?.string]
        for candidate in direct {
            if let s = candidate { return s }
        }
        if let linesVal = v["lines"] ?? v["output"], let lines = linesVal.array {
            return lines.map { item -> String in
                if let s = item.string { return s }
                return item["text"]?.string ?? ""
            }.joined(separator: "\n")
        }
        if let chunks = v["chunks"]?.array {
            return chunks.map { item -> String in
                if let s = item.string { return s }
                if let s = item["text"]?.string { return s }
                return item["data"]?.string ?? ""
            }.joined()
        }
        let pretty = v.prettyPrinted
        return pretty.isEmpty ? L10n.t("（无内容）") : pretty
    }
}
