import SwiftUI

/// Per-session summary sheet — the phone counterpart of dsh's right-side session panel:
/// the living environment (working directory, workspace, model, approval mode, host) plus
/// this session's background jobs and terminals. It refreshes while open.
struct SessionPanelSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var jobs: [PanelJob] = []
    @State private var terminals: [PanelTerminal] = []
    @State private var loading = false
    @State private var error: String?
    @State private var cancelling: Set<String> = []
    @State private var showAllJobs = false
    @State private var showAllTerminals = false

    private var workspace: Workspace? {
        guard let wid = app.session?.workspaceId else { return nil }
        return app.workspaces.first(where: { $0.workspaceId == wid })
    }

    private var cwd: String? {
        if let c = app.session?.cwd, !c.isEmpty { return c }
        if let p = workspace?.path, !p.isEmpty { return p }
        return nil
    }

    private var hostLine: String {
        let h = app.hostInfo
        var parts: [String] = []
        if let n = h?.displayName, !n.isEmpty { parts.append(n) }
        if let v = h?.dshVersion, !v.isEmpty { parts.append("dsh \(v)") }
        if let p = h?.platform, !p.isEmpty { parts.append(p) }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    private var approvalLabel: String {
        app.currentPolicy == "auto" ? L10n.t("免确认 · 直接运行") : L10n.t("逐次确认")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    environmentSection
                    jobsSection
                    terminalsSection
                    if let error {
                        ErrorBanner(text: error, onRetry: { Task { await load(initial: false) } })
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 34)
            }
            .background(Palette.bg.ignoresSafeArea())
            .navigationTitle(L10n.t("会话面板"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L10n.t("完成")) { dismiss() }
                        .accessibilityIdentifier("panel.close")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if loading && jobs.isEmpty && terminals.isEmpty {
                        ProgressView().controlSize(.mini).tint(Palette.muted)
                    } else {
                        Button {
                            Task { await load(initial: false) }
                        } label: {
                            Image(systemName: "arrow.clockwise").font(Font.dshScaled(size: 13, weight: .semibold))
                        }
                        .accessibilityLabel(L10n.t("刷新"))
                        .accessibilityIdentifier("panel.refresh")
                    }
                }
            }
            .refreshable { await load(initial: false) }
        }
        .task {
            await load(initial: true)
            // dsh's session panel is a live view: poll lightly while this sheet is visible.
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                if Task.isCancelled { break }
                await load(initial: false)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - environment

    private var environmentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: L10n.t("运行环境"))
            Card {
                VStack(alignment: .leading, spacing: 0) {
                    infoRow(icon: "folder", title: L10n.t("工作目录"),
                            value: cwd.map { PathUtil.baseName($0) } ?? "—",
                            detail: cwd)
                    divider
                    infoRow(icon: "square.stack.3d.up", title: L10n.t("工作区"),
                            value: workspace?.displayTitle ?? L10n.t("未分组"),
                            detail: workspace?.path ?? L10n.t("独立会话 · 不属于任何工作区"))
                    divider
                    infoRow(icon: "sparkles", title: L10n.t("模型"), value: app.currentModelLabel, detail: app.currentModel?.provider)
                    divider
                    infoRow(icon: "checkmark.shield", title: L10n.t("审批模式"), value: approvalLabel,
                            detail: app.session?.permissionPreset.map { "preset · \($0)" })
                    divider
                    infoRow(icon: "desktopcomputer", title: L10n.t("宿主"), value: hostLine, detail: nil)
                }
            }
            .accessibilityIdentifier("panel.environment")
        }
    }

    private var divider: some View {
        Rectangle().fill(Palette.line).frame(height: 0.7).padding(.horizontal, 12)
    }

    private func infoRow(icon: String, title: String, value: String, detail: String?) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: icon)
                .font(Font.dshScaled(size: 11.5, weight: .semibold))
                .foregroundStyle(Palette.accentInk)
                .frame(width: 22, alignment: .center)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Font.dshScaled(size: 10.5)).foregroundStyle(Palette.faint).lineLimit(1)
                Text(value)
                    .font(Font.dshScaled(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(2)
                    .truncationMode(.middle)
                if let detail, !detail.isEmpty, detail != value {
                    Text(detail)
                        .font(Typo.mono(10.5))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    // MARK: - jobs

    private var visibleJobs: [PanelJob] {
        showAllJobs ? jobs : Array(jobs.prefix(5))
    }

    private var jobsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: L10n.t("后台任务"), trailing: L10n.f("%@ 个", "\(jobs.count)"))
            Card {
                if jobs.isEmpty {
                    Text(loading ? L10n.t("正在读取任务…") : L10n.t("没有后台任务"))
                        .font(Font.dshScaled(size: 12.5))
                        .foregroundStyle(Palette.muted)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(visibleJobs.enumerated()), id: \.element.id) { idx, job in
                            jobRow(job)
                            if idx < visibleJobs.count - 1 { divider }
                        }
                        if jobs.count > 5 {
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) { showAllJobs.toggle() }
                            } label: {
                                Text(showAllJobs ? L10n.t("收起") : L10n.f("展开全部 %@ 个任务", "\(jobs.count)"))
                                    .font(Font.dshScaled(size: 11.5, weight: .semibold))
                                    .foregroundStyle(Palette.accentInk)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                            }
                            .buttonStyle(PressableStyle())
                            .accessibilityIdentifier("panel.jobs.toggle")
                        }
                    }
                }
            }
            if jobs.count > 0 || terminals.count > 0 {
                Button {
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { app.openRoute(.jobs) }
                } label: {
                    Label(L10n.t("查看全部任务与终端"), systemImage: "terminal")
                        .font(Font.dshScaled(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.accentInk)
                }
                .buttonStyle(PressableStyle())
                .accessibilityIdentifier("panel.jobs.all")
            }
        }
    }

    private func jobRow(_ job: PanelJob) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Circle().fill(job.isRunning ? Palette.green : Palette.faint).frame(width: 7, height: 7)
                Text(job.title)
                    .font(Font.dshScaled(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(2)
                Spacer(minLength: 4)
                Pill(text: job.status, tone: job.isRunning ? .green : (job.exitCode ?? 0) != 0 ? .red : .neutral)
            }
            if let cmd = job.command, !cmd.isEmpty {
                Text(cmd)
                    .font(Typo.mono(11))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(2)
            }
            HStack(spacing: 8) {
                if let st = job.startedAt {
                    Text(L10n.f("开始 %@", "\(Fmt.clockSeconds(st))")).font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint)
                }
                if let ec = job.exitCode {
                    Text("exit \(ec)").font(Typo.mono(11)).foregroundStyle(ec == 0 ? Palette.green : Palette.red)
                }
                Spacer(minLength: 4)
                if job.isRunning {
                    Button {
                        cancel(job)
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
                    .accessibilityIdentifier("panel.job.cancel.\(job.id)")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func cancel(_ job: PanelJob) {
        guard let sid = app.sessionId, !cancelling.contains(job.id) else { return }
        cancelling.insert(job.id)
        Task {
            do {
                _ = try await app.api.cancelJob(sid, jobId: job.id)
                app.toast(L10n.f("已请求取消任务「%@」", "\(job.title)"), tone: .amber)
                await load(initial: false)
            } catch {
                if app.handleUnauthorizedIfNeeded(error) { return }
                app.toast(L10n.f("取消失败 · %@", "\(app.errorText(error, action: L10n.t("取消任务")))"), tone: .red)
            }
            cancelling.remove(job.id)
        }
    }

    // MARK: - terminals

    private var visibleTerminals: [PanelTerminal] {
        showAllTerminals ? terminals : Array(terminals.prefix(5))
    }

    private var terminalsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: L10n.t("终端会话"), trailing: L10n.f("%@ 个", "\(terminals.count)"))
            Card {
                if terminals.isEmpty {
                    Text(loading ? L10n.t("正在读取终端…") : L10n.t("没有可查看的终端"))
                        .font(Font.dshScaled(size: 12.5))
                        .foregroundStyle(Palette.muted)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(visibleTerminals.enumerated()), id: \.element.id) { idx, t in
                            HStack(spacing: 7) {
                                Circle().fill(t.running ? Palette.green : Palette.faint).frame(width: 7, height: 7)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(t.title).font(Font.dshScaled(size: 12.5, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                                    if let c = t.cwd, !c.isEmpty {
                                        Text(c).font(Typo.mono(10.5)).foregroundStyle(Palette.faint).lineLimit(1).truncationMode(.middle)
                                    }
                                }
                                Spacer(minLength: 4)
                                Pill(text: t.running ? L10n.t("运行中") : L10n.t("已结束"), tone: t.running ? .green : .neutral)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            if idx < visibleTerminals.count - 1 { divider }
                        }
                        if terminals.count > 5 {
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) { showAllTerminals.toggle() }
                            } label: {
                                Text(showAllTerminals ? L10n.t("收起") : L10n.f("展开全部 %@ 个终端", "\(terminals.count)"))
                                    .font(Font.dshScaled(size: 11.5, weight: .semibold))
                                    .foregroundStyle(Palette.accentInk)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                            }
                            .buttonStyle(PressableStyle())
                            .accessibilityIdentifier("panel.terminals.toggle")
                        }
                    }
                }
            }
        }
    }

    // MARK: - data

    private func load(initial: Bool) async {
        guard let sid = app.sessionId else { return }
        if initial { loading = true }
        error = nil
        defer { if initial { loading = false } }
        do {
            async let j = app.api.jobs(sid)
            async let t = app.api.terminals(sid)
            let (rawJobs, rawTerms) = try await (j, t)
            guard sid == app.sessionId else { return }
            jobs = rawJobs.map(parseJob).sorted { a, b in
                if a.isRunning != b.isRunning { return a.isRunning && !b.isRunning }
                return (a.startedAt ?? 0) > (b.startedAt ?? 0)
            }
            terminals = rawTerms.map(parseTerminal)
        } catch {
            if app.handleUnauthorizedIfNeeded(error) { return }
            self.error = app.errorText(error, action: L10n.t("加载会话面板"))
        }
    }

    private func firstString(_ vals: [JSONValue?]) -> String? {
        for v in vals { if let s = v?.string, !s.isEmpty { return s } }
        return nil
    }

    private func firstInt(_ vals: [JSONValue?]) -> Int? {
        for v in vals { if let n = v?.int { return n } }
        return nil
    }

    private func firstDouble(_ vals: [JSONValue?]) -> Double? {
        for v in vals { if let n = v?.double { return n } }
        return nil
    }

    private func parseJob(_ v: JSONValue) -> PanelJob {
        let pidText: String? = firstInt([v["pid"]]).map { String($0) }
        let id: String = firstString([v["jobId"], v["job_id"], v["id"]]) ?? pidText ?? UUID().uuidString
        let title: String = firstString([v["title"], v["name"], v["command"], v["cmd"]]) ?? L10n.f("任务 %@", "\(id.prefix(8))")
        let command: String? = firstString([v["command"], v["cmd"]])
        let exitCode: Int? = firstInt([v["exitCode"], v["exit_code"]])
        let status: String = firstString([v["status"], v["state"]]) ?? (exitCode != nil ? "exited" : "unknown")
        let startedAt: Double? = firstDouble([v["startedAt"], v["started_at"], v["createdAt"]])
        return PanelJob(id: id, title: title, command: command, status: status,
                        startedAt: startedAt, exitCode: exitCode)
    }

    private func parseTerminal(_ v: JSONValue) -> PanelTerminal {
        let id: String = firstString([v["terminalId"], v["terminal_id"], v["tid"], v["id"]]) ?? UUID().uuidString
        let title: String = firstString([v["title"], v["name"], v["command"]]) ?? L10n.f("终端 %@", "\(id.prefix(8))")
        // HostBridge.terminals normalises dsh's terminal `state` (not `status` / `running`).
        let status: String = firstString([v["status"], v["state"]]) ?? ""
        var running = status.lowercased() == "running"
        if let b = v["running"]?.bool { running = b }
        return PanelTerminal(id: id, title: title, cwd: firstString([v["cwd"], v["path"]]), running: running)
    }
}

struct PanelJob: Identifiable, Equatable {
    var id: String
    var title: String
    var command: String?
    var status: String
    var startedAt: Double?
    var exitCode: Int?
    var isRunning: Bool {
        let s = status.lowercased()
        return s == "running" || s == "queued" || s == "pending" || s == "stopping"
    }
}

struct PanelTerminal: Identifiable, Equatable {
    var id: String
    var title: String
    var cwd: String?
    var running: Bool
}
