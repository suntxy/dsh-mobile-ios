import SwiftUI

/// Bottom banner tab 2 · 定时任务：列出 dsh 宿主的定时任务（启用中 / 已暂停 / 已结束），
/// 支持立即运行、暂停/恢复与删除。
struct SchedulesView: View {
    @EnvironmentObject var app: AppState
    @State private var deleteTarget: ScheduleEntry?
    @State private var editorTarget: ScheduleEditorTarget?
    private var section: ScheduleSection { app.scheduleSection }

    private var activeSchedules: [ScheduleEntry] { app.schedules.filter { $0.isActive } }
    private var pausedSchedules: [ScheduleEntry] { app.schedules.filter { $0.isPaused } }
    private var endedSchedules: [ScheduleEntry] { app.schedules.filter { $0.isEnded } }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            sectionBar
            if section == .tasks {
                tasksContent
            } else {
                ScheduleResultsView()
            }
        }
        .frame(maxWidth: PadLayout.pageMaxWidth)
        .background(Palette.bg.ignoresSafeArea())
        .task {
            await app.refreshSchedules()
            if app.scheduleSection == .results { await app.refreshScheduleResults() }
        }
        .onChange(of: app.scheduleSection) { _, newValue in
            if newValue == .results { Task { await app.refreshScheduleResults() } }
            else { Task { await app.refreshSchedules() } }
        }
        .sheet(item: $editorTarget) { target in
            ScheduleEditorSheet(existing: target.entry, workspaces: app.workspaces, currentSessionId: app.sessionId)
                .environmentObject(app)
        }
        .confirmationDialog(L10n.t("删除定时任务？"),
                            isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
                            titleVisibility: .visible) {
            if let t = deleteTarget {
                Button(L10n.f("删除「%@」", "\(t.displayTitle)"), role: .destructive) {
                    let target = t
                    deleteTarget = nil
                    Task { await app.deleteSchedule(target) }
                }
            }
            Button(L10n.t("取消"), role: .cancel) { deleteTarget = nil }
        } message: {
            Text(L10n.t("删除后无法恢复，已创建的历史会话不受影响。"))
        }
    }

    private var tasksContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !app.schedulesAvailable {
                    unsupportedCard
                } else if let err = app.schedulesError, app.schedules.isEmpty {
                    ErrorBanner(text: err) { Task { await app.refreshSchedules() } }
                } else if app.loadingSchedules && app.schedules.isEmpty {
                    loadingHint
                } else if app.schedules.isEmpty {
                    EmptyHint(icon: "calendar.badge.clock",
                              title: L10n.t("还没有定时任务"),
                              detail: L10n.t("点右上角 + 新建，或在桌面端 / 对话中让 dsh 创建"))
                } else {
                    if !activeSchedules.isEmpty { section(title: L10n.t("启用中"), tone: .green, items: activeSchedules) }
                    if !pausedSchedules.isEmpty { section(title: L10n.t("已暂停"), tone: .amber, items: pausedSchedules) }
                    if !endedSchedules.isEmpty { section(title: L10n.t("已结束"), tone: .neutral, items: endedSchedules) }
                    if let err = app.schedulesError {
                        ErrorBanner(text: err) { Task { await app.refreshSchedules() } }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 28)
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await app.refreshSchedules() }
    }

    /// Horizontal Tasks / Results switcher at the top of the Schedules page.
    private var sectionBar: some View {
        HStack(spacing: 4) {
            sectionTab(.tasks, icon: "list.bullet", id: "schedules.tab.tasks")
            sectionTab(.results, icon: "clock.arrow.circlepath", id: "schedules.tab.results")
        }
        .padding(3)
        .background(Capsule().fill(Palette.surface2))
        .frame(maxWidth: PadLayout.segmentedMaxWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    private func sectionTab(_ target: ScheduleSection, icon: String, id: String) -> some View {
        let selected = section == target
        return Button {
            withAnimation(.easeInOut(duration: 0.18)) { app.scheduleSection = target }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon).font(Font.dshScaled(size: 11.5, weight: .semibold))
                Text(target.label).font(Font.dshScaled(size: 13, weight: .semibold))
                if target == .results, app.scheduleResultsTotal > 0 {
                    Text("\(app.scheduleResultsTotal)")
                        .font(Font.dshScaled(size: 10, weight: .bold))
                        .foregroundStyle(selected ? Palette.muted : Palette.faint)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(selected ? Palette.surface3 : Palette.surface3.opacity(0.6)))
                }
            }
            .foregroundStyle(selected ? Palette.text : Palette.muted)
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(selected ? Palette.floating : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .stroke(selected ? Palette.line : Color.clear, lineWidth: 0.6)
            )
            .shadow(color: selected ? Palette.shadow.opacity(0.8) : .clear, radius: 6, y: 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - top bar

    private var topBar: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(L10n.t("定时任务"))
                        .font(Font.dshScaled(size: 26, weight: .bold))
                        .foregroundStyle(Palette.text)
                    if !app.schedules.isEmpty {
                        Text("\(app.schedules.count)")
                            .font(Font.dshScaled(size: 11, weight: .bold))
                            .foregroundStyle(Palette.muted)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Capsule().fill(Palette.surface2))
                    }
                }
                Text(L10n.t("自动触发 · 立即运行"))
                    .font(Font.dshScaled(size: 12, weight: .medium))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            HStack(spacing: 0) {
                if section == .tasks {
                    Button {
                        Haptics.soft()
                        editorTarget = ScheduleEditorTarget(entry: nil)
                    } label: {
                        Image(systemName: "plus")
                            .font(Font.dshScaled(size: 15, weight: .semibold))
                            .foregroundStyle(Palette.text)
                            .frame(width: 34, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel(L10n.t("新建定时任务"))
                    .accessibilityIdentifier("schedules.new")
                }
                Button {
                    Task {
                        if section == .tasks { await app.refreshSchedules() } else { await app.refreshScheduleResults() }
                    }
                } label: {
                    ZStack {
                        if app.loadingSchedules || app.loadingScheduleResults {
                            ProgressView().controlSize(.mini).tint(Palette.accentInk)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(Font.dshScaled(size: 13, weight: .medium))
                                .foregroundStyle(Palette.muted)
                        }
                    }
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
                .disabled(app.loadingSchedules || app.loadingScheduleResults)
                .accessibilityLabel(L10n.t("刷新定时任务"))
                .accessibilityIdentifier("schedules.refresh")
            }
            .padding(2)
            .background(Capsule().fill(Palette.floating))
            .overlay(Capsule().stroke(Palette.line, lineWidth: 0.6))
            .shadow(color: Palette.shadow.opacity(0.9), radius: 10, y: 3)
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    // MARK: - states

    private var loadingHint: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).tint(Palette.accentInk)
            Text(L10n.t("正在加载定时任务…")).font(Font.dshScaled(size: 13)).foregroundStyle(Palette.muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
    }

    private var unsupportedCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "calendar.badge.exclamationmark")
                .font(Font.dshScaled(size: 26, weight: .light))
                .foregroundStyle(Palette.faint)
            Text(L10n.t("当前网关不支持定时任务 · 请更新 dsh-mobile-gateway 插件"))
                .font(Font.dshScaled(size: 13, weight: .medium))
                .foregroundStyle(Palette.muted)
                .multilineTextAlignment(.center)
            Button {
                Task { await app.refreshSchedules() }
            } label: {
                Text(L10n.t("重试")).font(Font.dshScaled(size: 12, weight: .semibold)).foregroundStyle(Palette.accentInk)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .padding(.horizontal, 20)
    }

    // MARK: - sections / rows

    private func section(title: String, tone: Tone, items: [ScheduleEntry]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(tone == .neutral ? Palette.faint : tone.color).frame(width: 5, height: 5)
                Text(title)
                    .font(Font.dshScaled(size: 12.5, weight: .semibold))
                    .tracking(0.2)
                    .foregroundStyle(Palette.muted)
                Spacer()
                Text("\(items.count)").font(Font.dshScaled(size: 11.5)).foregroundStyle(Palette.faint)
            }
            .padding(.horizontal, 4)
            ForEach(items) { e in scheduleRow(e) }
        }
    }

    private func scheduleRow(_ e: ScheduleEntry) -> some View {
        let busy = app.isScheduleBusy(e.id)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(e.statusTone.color.opacity(0.13))
                        .frame(width: 34, height: 34)
                    Image(systemName: kindIcon(e.kind))
                        .font(Font.dshScaled(size: 13, weight: .semibold))
                        .foregroundStyle(e.statusTone == .neutral ? Palette.muted : e.statusTone.color)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(e.displayTitle)
                            .font(Font.dshScaled(size: 15, weight: .semibold))
                            .foregroundStyle(Palette.text)
                            .lineLimit(1)
                            // Row identity sits on the title: a card-level identifier would
                            // propagate down and overwrite the action buttons' own identifiers.
                            .accessibilityIdentifier("schedule.row.\(e.id)")
                        if e.executionActive == true {
                            Pill(text: L10n.t("执行中"), tone: .accent, filled: true)
                        }
                        Spacer(minLength: 2)
                        Pill(text: e.statusLabel, tone: e.statusTone)
                    }
                    HStack(spacing: 5) {
                        Image(systemName: "repeat").font(Font.dshScaled(size: 9, weight: .semibold))
                        Text(e.kindLabel).font(Font.dshScaled(size: 11, weight: .medium))
                        if let d = parseISO(e.scheduledAt) {
                            Text("·").font(Font.dshScaled(size: 11))
                            Image(systemName: "clock").font(Font.dshScaled(size: 9, weight: .semibold))
                            Text(Self.localTime.string(from: d)).font(Font.dshScaled(size: 11, weight: .medium))
                        }
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(Palette.faint)
                    if !e.scheduleRuleText.isEmpty && e.scheduleRuleText != e.kindLabel {
                        Text(e.scheduleRuleText)
                            .font(Typo.mono(11))
                            .foregroundStyle(Palette.accentInk.opacity(0.9))
                            .lineLimit(1)
                    }
                }
            }
            if let p = e.prompt, !p.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(p)
                    .font(Font.dshScaled(size: 12))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 43)
            }
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: "scope").font(Font.dshScaled(size: 10, weight: .semibold))
                    Text(e.targetLabel).font(Font.dshScaled(size: 11, weight: .medium)).lineLimit(1)
                }
                .foregroundStyle(Palette.faint)
                Spacer(minLength: 4)
                actionButton(icon: "play.fill", tone: .accent, busy: busy, enabled: !e.isEnded && !busy,
                             label: L10n.t("立即运行"), id: "schedule.run.\(e.id)") {
                    Task { await app.runSchedule(e) }
                }
                actionButton(icon: e.isActive ? "pause.fill" : "play.circle.fill",
                             tone: e.isActive ? .amber : .green, busy: false, enabled: !e.isEnded && !busy,
                             label: e.isActive ? L10n.t("暂停") : L10n.t("恢复"), id: "schedule.toggle.\(e.id)") {
                    Task { await app.toggleSchedule(e) }
                }
                actionButton(icon: "pencil", tone: .accent, busy: false, enabled: !busy,
                             label: L10n.t("编辑"), id: "schedule.edit.\(e.id)") {
                    editorTarget = ScheduleEditorTarget(entry: e)
                }
                actionButton(icon: "trash", tone: .red, busy: false, enabled: !busy,
                             label: L10n.t("删除"), id: "schedule.delete.\(e.id)") {
                    deleteTarget = e
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Palette.surface))
        .opacity(e.isEnded ? 0.72 : 1)
    }

    private func actionButton(icon: String, tone: Tone, busy: Bool, enabled: Bool, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Circle().fill(tone.bg)
                if busy {
                    ProgressView().controlSize(.mini).tint(Palette.accentInk)
                } else {
                    Image(systemName: icon)
                        .font(Font.dshScaled(size: 11, weight: .semibold))
                        .foregroundStyle(enabled ? tone.color : Palette.faint)
                }
            }
            .frame(width: 30, height: 30)
        }
        .buttonStyle(PressableStyle())
        .disabled(!enabled)
        .opacity(enabled || busy ? 1 : 0.45)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func kindIcon(_ kind: String?) -> String {
        switch kind {
        case "daily": return "sunrise.fill"
        case "weekly": return "calendar"
        case "every": return "timer"
        case "cron": return "gearshape.2.fill"
        case "after": return "hourglass"
        case "at": return "calendar.badge.clock"
        case "rrule": return "repeat"
        default: return "calendar.badge.clock"
        }
    }

    private func parseISO(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: raw) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: raw)
    }

    private static let localTime: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
}

private struct ScheduleEditorTarget: Identifiable {
    let id = UUID()
    let entry: ScheduleEntry?
}
