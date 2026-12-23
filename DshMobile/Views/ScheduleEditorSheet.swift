import SwiftUI

/// Phone form for creating a schedule or editing an existing one. Mirrors DSH's
/// `ScheduleCreateRequest` / `ScheduleEditRequest`: title, prompt, tagged timing rule,
/// and a target (new session in a workspace, or an existing session).
struct ScheduleEditorSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    let existing: ScheduleEntry?
    @State private var draft: ScheduleDraft
    @State private var errorText: String?
    @State private var saving = false

    init(existing: ScheduleEntry?, workspaces: [Workspace], currentSessionId: String?) {
        self.existing = existing
        if let existing {
            _draft = State(initialValue: ScheduleDraft(entry: existing, workspaces: workspaces, currentSessionId: currentSessionId))
        } else {
            var d = ScheduleDraft()
            d.workspaceId = workspaces.first?.workspaceId
            d.sessionId = currentSessionId
            _draft = State(initialValue: d)
        }
    }

    private var isEditing: Bool { existing != nil }
    private var weekdayNames: [(Int, String)] { [(1, "一"), (2, "二"), (3, "三"), (4, "四"), (5, "五"), (6, "六"), (7, "日")] }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    fieldGroup(L10n.t("任务")) {
                        VStack(spacing: 8) {
                            TextField(L10n.t("任务名称"), text: $draft.title)
                                .textFieldStyle(.plain)
                                .font(Font.dshScaled(size: 15, weight: .semibold))
                                .padding(.horizontal, 12).padding(.vertical, 10)
                                .background(RoundedRectangle(cornerRadius: 11).fill(Palette.surface2))
                                .overlay(RoundedRectangle(cornerRadius: 11).stroke(Palette.line, lineWidth: 0.8))
                                .accessibilityIdentifier("schedule.editor.title")
                            TextField(L10n.t("任务指令（模型每次会收到这段 Prompt）"), text: $draft.prompt, axis: .vertical)
                                .textFieldStyle(.plain)
                                .font(Font.dshScaled(size: 14))
                                .lineLimit(3...8)
                                .padding(.horizontal, 12).padding(.vertical, 10)
                                .background(RoundedRectangle(cornerRadius: 11).fill(Palette.surface2))
                                .overlay(RoundedRectangle(cornerRadius: 11).stroke(Palette.line, lineWidth: 0.8))
                                .accessibilityIdentifier("schedule.editor.prompt")
                        }
                    }

                    fieldGroup(L10n.t("定时规则")) {
                        VStack(alignment: .leading, spacing: 10) {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(ScheduleDraft.kinds, id: \.id) { k in
                                        Button {
                                            withAnimation(.easeInOut(duration: 0.15)) { draft.kind = k.id }
                                        } label: {
                                            HStack(spacing: 5) {
                                                Image(systemName: k.icon).font(Font.dshScaled(size: 11, weight: .semibold))
                                                Text(L10n.t(k.label)).font(Font.dshScaled(size: 12.5, weight: .semibold))
                                            }
                                            .foregroundStyle(draft.kind == k.id ? Palette.accentInk : Palette.muted)
                                            .padding(.horizontal, 11).padding(.vertical, 7)
                                            .background(Capsule().fill(draft.kind == k.id ? Palette.accent.opacity(0.16) : Palette.surface2))
                                            .overlay(Capsule().stroke(draft.kind == k.id ? Palette.accent.opacity(0.6) : Palette.line, lineWidth: 0.9))
                                        }
                                        .buttonStyle(PressableStyle())
                                        .accessibilityIdentifier("schedule.editor.kind.\(k.id)")
                                        .accessibilityAddTraits(draft.kind == k.id ? .isSelected : [])
                                    }
                                }
                            }
                            kindFields
                        }
                    }

                    fieldGroup(L10n.t("执行目标")) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 8) {
                                targetChip("new", icon: "plus.circle", label: L10n.t("新建会话"))
                                if draft.sessionId != nil || draft.targetMode == "session" {
                                    targetChip("session", icon: "bubble.left", label: L10n.t("指定会话"))
                                }
                            }
                            if draft.targetMode == "new" {
                                workspacePicker
                            } else {
                                Text(sessionTargetLabel)
                                    .font(Font.dshScaled(size: 12.5))
                                    .foregroundStyle(Palette.muted)
                                    .padding(.horizontal, 10).padding(.vertical, 8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(RoundedRectangle(cornerRadius: 10).fill(Palette.surface2))
                            }
                        }
                    }

                    if let errorText {
                        Text(errorText).font(Font.dshScaled(size: 12.5)).foregroundStyle(Palette.red)
                            .accessibilityIdentifier("schedule.editor.error")
                    }
                    Text(L10n.f("保存后由 dsh 宿主按规则执行；时区使用当前设备时区（%@）", TimeZone.current.identifier))
                        .font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Palette.bg.ignoresSafeArea())
            .navigationTitle(isEditing ? L10n.t("编辑定时任务") : L10n.t("新建定时任务"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L10n.t("取消")) { dismiss() }
                        .accessibilityIdentifier("schedule.editor.cancel")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        save()
                    } label: {
                        if saving { ProgressView().controlSize(.mini) } else { Text(L10n.t("保存")).fontWeight(.semibold) }
                    }
                    .disabled(saving)
                    .accessibilityIdentifier("schedule.editor.save")
                }
            }
        }
    }

    private var kindFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            if draft.kind == "daily" || draft.kind == "weekly" {
                HStack {
                    Text(L10n.t("时间（24 小时制）")).font(Font.dshScaled(size: 12.5)).foregroundStyle(Palette.muted)
                    Spacer()
                    TextField("09:00", text: $draft.timeText)
                        .multilineTextAlignment(.trailing)
                        .font(Typo.monoBold(14))
                        .keyboardType(.numbersAndPunctuation)
                        .frame(width: 90)
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 9).fill(Palette.surface2))
                        .accessibilityIdentifier("schedule.editor.time")
                }
                if draft.kind == "weekly" {
                    HStack(spacing: 6) {
                        ForEach(weekdayNames, id: \.0) { day, name in
                            Button {
                                if draft.weekdays.contains(day) { draft.weekdays.remove(day) } else { draft.weekdays.insert(day) }
                            } label: {
                                Text(name).font(Font.dshScaled(size: 12, weight: .semibold))
                                    .frame(maxWidth: .infinity).frame(height: 32)
                                    .foregroundStyle(draft.weekdays.contains(day) ? Palette.accentInk : Palette.muted)
                                    .background(RoundedRectangle(cornerRadius: 8).fill(draft.weekdays.contains(day) ? Palette.accent.opacity(0.18) : Palette.surface2))
                                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(draft.weekdays.contains(day) ? Palette.accent.opacity(0.6) : Palette.line, lineWidth: 0.8))
                            }
                            .buttonStyle(PressableStyle())
                            .accessibilityIdentifier("schedule.editor.weekday.\(day)")
                            .accessibilityAddTraits(draft.weekdays.contains(day) ? .isSelected : [])
                        }
                    }
                }
            } else if draft.kind == "every" || draft.kind == "after" {
                HStack {
                    Text(draft.kind == "every" ? L10n.t("间隔（分钟）") : L10n.t("延时（分钟）")).font(Font.dshScaled(size: 12.5)).foregroundStyle(Palette.muted)
                    Spacer()
                    TextField("60", text: $draft.minutesText)
                        .multilineTextAlignment(.trailing)
                        .font(Typo.monoBold(14)).keyboardType(.numberPad).frame(width: 90)
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 9).fill(Palette.surface2))
                        .accessibilityIdentifier("schedule.editor.minutes")
                }
                if draft.kind == "every" {
                    Text(L10n.t("最短 1 分钟；宿主按固定间隔重复执行。")).font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint)
                }
            } else if draft.kind == "cron" {
                TextField("0 9 * * 1-5", text: $draft.cronText)
                    .font(Typo.mono(13))
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Palette.surface2))
                    .accessibilityIdentifier("schedule.editor.cron")
                Text(L10n.t("5 段 Cron：分 时 日 月 周（如 0 9 * * 1-5 = 工作日 09:00）")).font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint)
            } else if draft.kind == "at" {
                TextField("2026-12-24T09:00", text: $draft.atText)
                    .font(Typo.mono(13))
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Palette.surface2))
                    .accessibilityIdentifier("schedule.editor.at")
                Text(L10n.t("格式：yyyy-MM-ddTHH:mm（设备本地时区）")).font(Font.dshScaled(size: 11)).foregroundStyle(Palette.faint)
            }
        }
    }

    private func targetChip(_ mode: String, icon: String, label: String) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) { draft.targetMode = mode }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).font(Font.dshScaled(size: 11, weight: .semibold))
                Text(label).font(Font.dshScaled(size: 12.5, weight: .semibold))
            }
            .foregroundStyle(draft.targetMode == mode ? Palette.accentInk : Palette.muted)
            .padding(.horizontal, 11).padding(.vertical, 7)
            .background(Capsule().fill(draft.targetMode == mode ? Palette.accent.opacity(0.16) : Palette.surface2))
            .overlay(Capsule().stroke(draft.targetMode == mode ? Palette.accent.opacity(0.6) : Palette.line, lineWidth: 0.9))
        }
        .buttonStyle(PressableStyle())
        .accessibilityIdentifier("schedule.editor.target.\(mode)")
        .accessibilityAddTraits(draft.targetMode == mode ? .isSelected : [])
    }

    private var workspacePicker: some View {
        Menu {
            ForEach(app.workspaces) { ws in
                Button {
                    draft.workspaceId = ws.workspaceId
                } label: {
                    Label(ws.displayTitle, systemImage: draft.workspaceId == ws.workspaceId ? "checkmark" : "folder")
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "folder").foregroundStyle(Palette.accentInk)
                Text(draft.workspaceId.flatMap { id in app.workspaces.first(where: { $0.workspaceId == id })?.displayTitle } ?? L10n.t("选择工作区"))
                    .font(Font.dshScaled(size: 12.5, weight: .medium)).foregroundStyle(Palette.text).lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").font(Font.dshScaled(size: 8, weight: .bold)).foregroundStyle(Palette.faint)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10).fill(Palette.surface2))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.line, lineWidth: 0.8))
        }
        .accessibilityIdentifier("schedule.editor.workspace")
    }

    private var sessionTargetLabel: String {
        if let sid = draft.sessionId, sid == app.sessionId, let s = app.session {
            return L10n.f("当前会话：%@", s.title ?? sid)
        }
        return draft.sessionId ?? L10n.t("未选择会话")
    }

    private func save() {
        let missing = draft.targetMode == "new" && (draft.workspaceId == nil || !app.workspaces.contains(where: { $0.workspaceId == draft.workspaceId }))
        if let error = draft.validationError(missingWorkspace: missing) {
            errorText = error
            return
        }
        errorText = nil
        saving = true
        Task {
            let ok: Bool
            if let existing {
                ok = await app.updateSchedule(existing, draft: draft)
            } else {
                ok = await app.createSchedule(draft)
            }
            saving = false
            if ok { dismiss() }
        }
    }

    @ViewBuilder
    private func fieldGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(Font.dshScaled(size: 11.5, weight: .bold)).tracking(0.7).foregroundStyle(Palette.faint)
            content()
        }
    }
}
